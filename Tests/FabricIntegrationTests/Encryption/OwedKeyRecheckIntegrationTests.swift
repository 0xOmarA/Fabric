import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// A key owed to a device is checked again against the sharing rule as it stands when the device's channel finally
/// opens, never as it stood when the key was owed (EI 1.17 to 1.19; the audit's B-3), against tuwunel and nio. Carol's
/// key claim is held, so the room's key, and the key that replaced it, are owed to her device; then something changes;
/// then her claim answers and opens her channel, which wakes the late shares. A device the rule refuses now gets no
/// key: no encrypted to-device request goes out after the claim answers, and no share of hers is pending, encrypted or
/// sent (each is withheld, gone, or still waiting to be checked again). With
/// nothing changed, the same steps do send her the keys, so the oracle can see a share.
@Suite(.scratchDirectory)
struct OwedKeyRecheckIntegrationTests {
    /// Nothing changes: her channel opens and both owed keys go to her.
    @Test func withNothingChangedTheOwedKeysGoWhenTheChannelOpens() async throws {
        // Arrange
        let change = Change.nothing

        // Act
        let run = try await Self.owedKeys(after: change)

        // Assert
        #expect(run.precondition)
        #expect(run.encryptedSharesSent > 0)
        #expect(!run.carolStates.isEmpty && run.carolStates.allSatisfy { $0 == Self.encrypted || $0 == Self.sent })
    }

    /// Carol leaves the room before her channel opens: no key goes to her.
    @Test func aDeviceWhoseOwnerLeftGetsNoOwedKey() async throws {
        // Arrange
        let change = Change.ownerLeaves

        // Act
        let run = try await Self.owedKeys(after: change)

        // Assert
        #expect(run.precondition)
        #expect(run.encryptedSharesSent == 0)
        #expect(!run.carolStates.contains { Self.holdsOrWillHold.contains($0) })
    }

    /// Carol signs her device out before her channel opens, so her list no longer has it: no key goes to it.
    @Test func aDeviceRemovedSinceGetsNoOwedKey() async throws {
        // Arrange
        let change = Change.deviceRemoved

        // Act
        let run = try await Self.owedKeys(after: change)

        // Assert
        #expect(run.precondition)
        #expect(run.encryptedSharesSent == 0)
        #expect(!run.carolStates.contains { Self.holdsOrWillHold.contains($0) })
    }

    /// Carol's server lists her device with other keys before her channel opens (a replaced device): no key goes to
    /// it.
    @Test func aDeviceWhoseKeysWereReplacedGetsNoOwedKey() async throws {
        // Arrange
        let change = Change.deviceKeysReplaced

        // Act
        let run = try await Self.owedKeys(after: change)

        // Assert
        #expect(run.precondition)
        #expect(run.encryptedSharesSent == 0)
        #expect(!run.carolStates.contains { Self.holdsOrWillHold.contains($0) })
    }

    /// The account narrows its sharing choice to cross-signed devices before her channel opens; her device, whose
    /// owner publishes no identity, is refused now: no key goes to it.
    @Test func aNarrowedSharingChoiceRefusesTheOwedKey() async throws {
        // Arrange
        let change = Change.choiceNarrowed

        // Act
        let run = try await Self.owedKeys(after: change)

        // Assert
        #expect(run.precondition)
        #expect(run.encryptedSharesSent == 0)
        #expect(!run.carolStates.contains { Self.holdsOrWillHold.contains($0) })
    }

    /// Under the same choice, carol publishes a cross-signing identity and does not sign this device before her
    /// channel opens: the device is no longer one the choice allows, so no key goes to it.
    @Test func aDeviceTheChoiceNoLongerAllowsGetsNoOwedKey() async throws {
        // Arrange
        let change = Change.deviceNoLongerAllowed

        // Act
        let run = try await Self.owedKeys(after: change)

        // Assert
        #expect(run.precondition)
        #expect(run.encryptedSharesSent == 0)
        #expect(!run.carolStates.contains { Self.holdsOrWillHold.contains($0) })
    }

    /// The room's key is replaced while carol's share of it is still pending (a send waits for her channel), then the
    /// choice narrows: the replaced key's pending share is checked again too, and no key goes to her.
    @Test func aPendingShareOfAReplacedKeyIsCheckedAgain() async throws {
        // Arrange
        let change = Change.choiceNarrowed

        // Act
        let run = try await Self.owedKeys(after: change, replacedWhilePending: true)

        // Assert
        #expect(run.precondition)
        #expect(run.encryptedSharesSent == 0)
        #expect(!run.carolStates.contains { Self.holdsOrWillHold.contains($0) })
    }

    /// `key_share.state` of a share encrypted into its request.
    static let encrypted: Int64 = 2
    /// `key_share.state` of a share sent.
    static let sent: Int64 = 3
    /// `key_share.state` of a share that went or is about to go: pending, encrypted, sent.
    static let holdsOrWillHold: Set<Int64> = [1, 2, 3]

    /// What changes between the key being owed and the channel opening.
    enum Change {
        /// Nothing.
        case nothing
        /// Carol leaves the room.
        case ownerLeaves
        /// Carol signs her device out.
        case deviceRemoved
        /// Carol's server lists her device with other keys.
        case deviceKeysReplaced
        /// The account's choice narrows to cross-signed devices only.
        case choiceNarrowed
        /// Carol publishes an identity that does not sign her device.
        case deviceNoLongerAllowed
    }

    /// What a run saw.
    struct Run: Sendable {
        /// Carol's device was owed a key on a replaced session and on the current one before the change, the replaced
        /// one in the state the run asked for.
        let precondition: Bool
        /// Encrypted to-device requests after her claim answered.
        let encryptedSharesSent: Int
        /// The states of carol's device's shares, every session, at the end.
        let carolStates: [Int64]
    }

    /// Carol's device is owed the room's first key (replaced since) and its second, while her claim is held; `change`
    /// happens; her claim answers; time moves on in short steps.
    static func owedKeys(after change: Change, replacedWhilePending: Bool = false) async throws -> Run {
        try await EncryptionScenario.with(policy: StoredSharingPolicy()) { scenario in
            let bob = try await scenario.register("bob")
            let carol = try await scenario.register("carol")
            let nio = try await scenario.nio(bob)
            let carolsNio = try await scenario.nio(carol)
            let room = try await scenario.encryptedRoom(createdBy: nio)
            let device = scenario.device
            try await device.store.write { txn throws(StoreFailure) in try SharingPolicyStore.setAccount(.crossSignedOrIdentityless, in: &txn) }
            let run = try await device.withEngine { engine in
                let driver = SendDriver(device: device, engine: engine)
                _ = try await driver.send(try .text("before carol"), to: room).sent()
                try await OwedKeyClaimIntegrationTests.join(carol, carolsNio, to: room, invitedBy: nio, in: scenario)
                _ = try await scenario.proxy.addRule(
                    ProxyMatch(method: .post, path: "^/_matrix/client/v3/keys/claim$"), .hold(name: "claim", until: .release))
                if replacedWhilePending {
                    let sending = driver.start(try .text("owed while pending"), to: room)
                    try await scenario.settle()
                    try await RetiredSessionOwedKeyIntegrationTests.retire(room, in: device.store)
                    await scenario.time.advance(by: .seconds(10))
                    try await scenario.settle()
                    _ = try await sending.value.sent()
                } else {
                    for text in ["first owed", "second owed"] {
                        let sending = driver.start(try .text(text), to: room)
                        try await scenario.settle()
                        await scenario.time.advance(by: .seconds(10))
                        try await scenario.settle()
                        _ = try await sending.value.sent()
                        if text == "first owed" {
                            try await RetiredSessionOwedKeyIntegrationTests.retire(room, in: device.store)
                        }
                    }
                }
                let owed = try await Self.shares(of: carol, in: device.store)
                let precondition =
                    owed.contains { $0.retired && $0.state == (replacedWhilePending ? 1 : 5) } && owed.contains { !$0.retired && $0.state == 5 }
                try await Self.apply(change, carol: carol, carolsNio: carolsNio, room: room, in: scenario)
                let before = try await scenario.puts(containing: "/sendToDevice/m.room.encrypted/").count
                try await scenario.proxy.clearRules()
                _ = try await scenario.proxy.release(name: "claim")
                try await scenario.settle()
                try await scenario.advance(by: .seconds(120))
                let after = try await scenario.puts(containing: "/sendToDevice/m.room.encrypted/").count
                let states = try await Self.shares(of: carol, in: device.store).map(\.state)
                return Run(precondition: precondition, encryptedSharesSent: after - before, carolStates: states)
            }
            await nio.stop()
            await carolsNio.stop()
            return run
        }
    }

    /// Makes `change` happen and lets alice's device read it.
    static func apply(_ change: Change, carol: TestAccount, carolsNio: NioPeer, room: RoomId, in scenario: EncryptionScenario) async throws {
        let device = scenario.device
        switch change {
        case .nothing:
            return
        case .ownerLeaves:
            try await carolsNio.leave(room)
            try await device.sync()
        case .deviceRemoved:
            _ = try await scenario.server.request(
                RawAdminRequest(method: .post, path: "/_matrix/client/v3/logout", body: .object(JSONObject())), as: carol)
            try await device.sync()
        case .deviceKeysReplaced:
            let forged = try await carolsNio.peer.send(
                "ext_ei_forge_device_keys", ["user_id": .string(carol.userID.rawValue), "device_id": .string(carol.deviceID.rawValue)])
            _ = try await scenario.proxy.addRule(
                ProxyMatch(method: .post, path: "^/_matrix/client/v3/keys/query$"),
                .rewrite([.set(path: "device_keys/\(carol.userID.rawValue)/\(carol.deviceID.rawValue)", value: try forged.member("device_keys").value())]))
            try await EncryptionInspection.markDirty(carol.userID, device: device)
        case .choiceNarrowed:
            try await device.store.write { txn throws(StoreFailure) in try SharingPolicyStore.setAccount(.crossSignedOnly, in: &txn) }
        case .deviceNoLongerAllowed:
            _ = try await carolsNio.peer.send("ext_ei_xsign_bootstrap", .object(JSONObject()))
            try await EncryptionInspection.markDirty(carol.userID, device: device)
        }
        try await scenario.settle()
    }

    /// Carol's device's shares in `store`, each with whether its session is a replaced one.
    static func shares(of carol: TestAccount, in store: E2EEStore) async throws -> [OwedShare] {
        try await store.read { txn throws(StoreFailure) in try txn.query(CarolShares.ofDevice, carol.deviceID.rawValue) }
    }
}

/// One share of carol's device.
struct OwedShare: Sendable, SQLRowDecodable {
    /// `key_share.state`.
    let state: Int64
    /// Whether the session is a replaced one.
    let retired: Bool

    /// Decodes `state, retired`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        state = try row.int64(0)
        retired = try row.int64(1) == 1
    }
}

/// A device's shares, every session.
private enum CarolShares: StoreQuery {
    /// By device ID.
    case ofDevice

    /// The device ID.
    typealias Bindings = String
    /// One share.
    typealias Row = OwedShare

    /// The SQL.
    var sql: StaticString {
        """
        SELECT s.state, EXISTS (SELECT 1 FROM retired_outbound AS r WHERE r.session_id = s.session_id) FROM key_share AS s
        WHERE s.device_id = ?1 ORDER BY s.session_id
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
