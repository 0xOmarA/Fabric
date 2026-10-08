import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Identity pins (EI 1.23; verification report mode 7): another user's master key is pinned on first sight, and a
/// reset of that identity shows at Fabric's next sync, without a restart. bob is a nio peer whose identity the
/// cross-signing driver publishes and replaces (with user-interactive auth); tuwunel reports the change in
/// `device_lists.changed` because bob shares an encrypted room with alice. Level L1 for the server's change
/// signal and key objects. Verifying a changed identity releases the sends its change blocked (EI 1.18).
@Suite(.scratchDirectory)
struct IdentityPinIntegrationTests {
    /// bob's identity is pinned on first sight; bob resets it; the next sync shows the change unacknowledged, and
    /// acknowledging it pins the new key.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func peerIdentityResetShownOnNextSync() async throws {
        try await VerificationScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let driver = try await scenario.driver(bob)
            _ = try await driver.identity()
            try await Self.shareEncryptedRoom(scenario, with: driver)
            try await scenario.device.track([bob.userID])
            let before = try await Self.identity(of: bob.userID, on: scenario.device)

            // Act
            let reset = try await driver.identity(password: bob.password)
            try await scenario.device.syncUntil("the reset to show") { txn throws(StoreFailure) in
                try TrustGraph.userIdentity(of: bob.userID, in: txn) != .pinned
            }
            let after = try await Self.identity(of: bob.userID, on: scenario.device)
            try await scenario.device.store.write { txn throws(StoreFailure) in
                try IdentityPins.acknowledge(bob.userID, in: &txn)
            }
            let acknowledged = try await Self.identity(of: bob.userID, on: scenario.device)
            let pinned = try await scenario.device.store.read { txn throws(StoreFailure) in
                guard case .interned(let nid) = try txn.lookup(bob.userID) else { return PinLookup.confirmedAbsent }
                return try IdentityPins.pin(of: nid, in: txn)
            }

            // Assert
            await driver.nio.stop()
            #expect(before == .pinned)
            #expect(after == .changedUnacknowledged)
            #expect(acknowledged == .pinned)
            #expect(pinned == .found(StoredPin(masterKey: try Ed25519PublicKey(base64: reset.master).bytes, state: .pinned, previousKey: nil)))
        }
    }

    /// bob's identity is verified (the pin a completed verification writes, set here directly: weaker oracle for
    /// how it became verified); bob resets it; the next sync shows `verifiedThenChanged`, the stronger warning.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func verifiedPeerIdentityResetShowsVerifiedThenChanged() async throws {
        try await VerificationScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let driver = try await scenario.driver(bob)
            let first = try await driver.identity()
            try await Self.shareEncryptedRoom(scenario, with: driver)
            try await scenario.device.track([bob.userID])
            let master = try Ed25519PublicKey(base64: first.master)
            let marked = try await scenario.device.store.write { txn throws(StoreFailure) in
                try IdentityPins.markVerified(bob.userID, master: master, in: &txn)
            }

            // Act
            _ = try await driver.identity(password: bob.password)
            try await scenario.device.syncUntil("the reset to show") { txn throws(StoreFailure) in
                try TrustGraph.userIdentity(of: bob.userID, in: txn) != .verified
            }
            let after = try await Self.identity(of: bob.userID, on: scenario.device)

            // Assert
            await driver.nio.stop()
            #expect(marked == .written)
            #expect(after == .verifiedThenChanged)
        }
    }

    /// bob resets his identity, which blocks alice's send to him (a send gated as DC's is, parked
    /// `blockedByPolicy`); bob's driver then requests verification by to-device and alice verifies bob by SAS, the
    /// driver's MAC covering the new master key: the verification marks the new key verified and, in the same
    /// transaction, reopens the send, which then goes out (EI 1.18: verifying unparks it). Level L2 for the SAS
    /// MACs (vodozemac), L1 for the identity change.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func verifyingAChangedPeerReleasesTheSendItBlocked() async throws {
        try await VerificationScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let driver = try await scenario.driver(bob)
            _ = try await driver.identity()
            try await Self.shareEncryptedRoom(scenario, with: driver)
            let device = scenario.device
            try await device.track([bob.userID])
            let reset = try await driver.identity(password: bob.password)
            try await device.syncUntil("the reset to show") { txn throws(StoreFailure) in
                try TrustGraph.userIdentity(of: bob.userID, in: txn) == .changedUnacknowledged
            }
            let room = try RoomId("!direct:fabric.test")
            device.rooms.set(room, joined: [scenario.alice.userID, bob.userID])
            let send = try await GatedSends.insert(in: room, gatedBy: [bob.userID], parking: .blockedByPolicy, kinds: device.kinds, store: device.store)
            let parked = try await GatedSends.settle(send, kinds: device.kinds, store: device.store)
            let macKeys = [
                MacEntry(id: "ed25519:\(bob.deviceID.rawValue)", value: reset.deviceKey), MacEntry(id: "ed25519:\(reset.master)", value: reset.master),
            ]

            // Act
            let run = try await DriverRequestRun.throughMacs(scenario, driver: driver, txn: "release-by-verification", macKeys: macKeys)
            try await device.waitForPhase(run.flow, "verified") { if case .done = $0 { true } else { false } }
            try await GatedSends.runIfPending(send, kinds: device.kinds, store: device.store)
            let afterVerification = try await GatedSends.state(of: send, in: device.store)

            // Assert
            await driver.nio.stop()
            let master = try Ed25519PublicKey(base64: reset.master)
            #expect(parked == .parked(.blockedByPolicy))
            #expect(try await device.flow(run.flow)?.phase == .done(.verified(VerifiedSubjects(user: bob.userID, device: bob.deviceID, masterKey: master))))
            #expect(try await Self.identity(of: bob.userID, on: device) == .verified)
            #expect(afterVerification == nil)
        }
    }

    /// bob creates an encrypted room and invites alice, who joins on the server.
    private static func shareEncryptedRoom(_ scenario: VerificationScenario, with driver: VerifyDriver) async throws {
        let room = try await driver.nio.createRoom(name: "pins", encryption: .encrypted, invite: [scenario.alice.userID])
        _ = try await scenario.instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/join/\(room.rawValue)", body: .object(JSONObject())), as: scenario.alice
        ).requiring(status: 200..<300, path: "join")
        try await scenario.device.sync()
    }

    /// The identity state of `user` on `device`.
    private static func identity(of user: UserId, on device: VerificationDevice) async throws -> UserIdentityState {
        try await device.store.read { txn throws(StoreFailure) in try TrustGraph.userIdentity(of: user, in: txn) }
    }
}
