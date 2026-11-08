import FabricAccount
import FabricCore
import FabricE2EE
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestStore
import Foundation
import Testing

/// An upgrade the server answers for another user or another device (EI 1.36 step 3; DC 9.10 "carryHeld"), in process
/// on a `LifecycleMac`: the production `ProcessRuntime` of the app, whose requests go through the production
/// `RequestCoordinator` to `MemoryHomeserver`'s `ServerModel`, which answers the upgrade's registration as
/// `FabricTestServer.GuestUpgrade` says, on the Mac's manual clock (`LifecycleProcess.settle`).
///
/// A kill during the carry's publication is `AccountLifecycleCrashMatrixTests/carryHeldKilledAfterItsReadPublishesTheGuestsReadPositionOnce`'s
/// subject, the copy of the guest's verified pins `SalvageRetiredJobTests`' and `RetiredSalvageSourcesTests`'.
@Suite(.scratchDirectory)
struct GuestUpgradeElsewhereTests {
    /// Answered for another user, the attempt ends `separateAccount`: the answer is added as a separate member account
    /// of that user and the guest's row is unchanged (guest access, `active`), still the only row of the guest's user.
    @Test func anUpgradeAnsweredForAnotherUserAddsASeparateAccountAndLeavesTheGuest() async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: .anotherUser)
        let guest = try await GuestSeed.signIn(on: mac)

        // Act
        let round = try await ElsewhereRound.anotherUser(guest: guest, on: mac)

        // Assert
        #expect(round.outcome == "separateAccount")
        #expect(round.guestRow == "guest active")
        #expect(round.otherRows == ["member active"])
        #expect(round.otherUserDiffers)
        #expect(round.rowsOfTheGuestsUser == 1)
        #expect(round.ledgerViolations == [])
    }

    /// Answered for another device, the attempt ends `upgradedOnNewDevice`: the new device's row records the guest in
    /// `replaces` and is `active` with member access on another device, while the guest is `retired(replacedAtUpgrade)`,
    /// so the registry holds one ownable row of the user. The guest store's Megolm sessions are salvaged, so Bob's
    /// message that only the guest's device received decrypts in the new store and `retired_salvage` records the guest
    /// store done; `sync.carryHeld` publishes the read position the guest held once, at the newest message, answered
    /// 200, and `carried_from` records the guest store once.
    @Test func anUpgradeAnsweredForAnotherDeviceReplacesTheGuestAndCarriesItsKeysAndPosition() async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: .anotherDevice(.kept))
        mac.server.addRoute(LifecycleMac.receipts)
        let guest = try await GuestSeed.signIn(on: mac)
        let bob = try InProcessPeer(connection: mac.server, account: try mac.model.registerUser("bob"))
        try await bob.uploadKeys()

        // Act
        let round = try await ElsewhereRound.anotherDevice(guest: guest, bob: bob, on: mac)

        // Assert
        #expect(round.outcome == "upgradedOnNewDevice")
        #expect(round.decryptedByGuest == ElsewhereRound.secret)
        #expect(round.replacing?.replaces == .replacing(guest.key))
        #expect(round.replacing?.stage == .active)
        #expect(round.replacing?.access == .member)
        #expect(round.replacing?.deviceId != guest.model.deviceId)
        #expect(round.guestStage == .retired(.replacedAtUpgrade))
        #expect(round.ownableRowsOfTheUser == 1)
        #expect(round.decryptedInNewStore == ElsewhereRound.secret)
        #expect(round.salvage == ["\(guest.key.rawValue) done"])
        #expect(round.receipts == [round.newestReceipt])
        #expect(round.receiptStatuses == [200])
        #expect(round.carried == [guest.key])
        #expect(round.ledgerViolations == [])
    }
}

/// The two upgrades answered elsewhere and what the registry and the new store hold after each.
struct ElsewhereRound: Sendable {
    /// Bob's encrypted message.
    static let secret = "only for the guest's device"

    /// The attempt's outcome.
    let outcome: String
    /// The guest's row as `access stage` at the end (another-user round).
    let guestRow: String
    /// The other rows as `access stage` (another-user round).
    let otherRows: [String]
    /// Whether the other rows name a user other than the guest's (another-user round).
    let otherUserDiffers: Bool
    /// The rows of the guest's user at the end (another-user round).
    let rowsOfTheGuestsUser: Int
    /// The body the guest decrypted before the upgrade (another-device round).
    let decryptedByGuest: String?
    /// The row that replaces the guest (another-device round).
    let replacing: RegisteredAccount?
    /// The guest's stage at the end (another-device round).
    let guestStage: AccountStage?
    /// The ownable rows of the user at the end (another-device round).
    let ownableRowsOfTheUser: Int
    /// The body the new store decrypted (another-device round).
    let decryptedInNewStore: String?
    /// The new store's `retired_salvage` rows as `source state` (another-device round).
    let salvage: [String]
    /// The read receipts the server got, as `room event` (another-device round).
    let receipts: [String]
    /// Their answers' statuses (another-device round).
    let receiptStatuses: [Int?]
    /// The receipt of the newest message the guest read (another-device round).
    let newestReceipt: String
    /// The sources the new store carried (another-device round).
    let carried: [AccountKey]
    /// The registry ledger's violations.
    let ledgerViolations: [String]

    /// The guest upgrades on a server that answers for another user.
    static func anotherUser(guest: GuestSeed, on mac: LifecycleMac) async throws -> ElsewhereRound {
        let ran = try await mac.incarnation { life -> ElsewhereRound in
            let app = try await life.launch(.app)
            try await app.settle(owning: guest.key)
            let outcome = await app.upgrade.attempt(guest.key, password: LifecycleMac.password, responder: ModelTokenAnswer())
            try await app.settle()
            let rows = try await app.registry.accounts()
            try await app.quit()
            let others = rows.filter { $0.key != guest.key }
            return ElsewhereRound(
                outcome: RemovalWords.describe(outcome),
                guestRow: rows.first { $0.key == guest.key }.map { "\($0.access) \(RemovalWords.describe($0.stage))" } ?? "none",
                otherRows: others.map { "\($0.access) \(RemovalWords.describe($0.stage))" },
                otherUserDiffers: !others.isEmpty && others.allSatisfy { $0.userId != guest.model.userId },
                rowsOfTheGuestsUser: rows.filter { $0.userId == guest.model.userId }.count, decryptedByGuest: nil, replacing: nil, guestStage: nil,
                ownableRowsOfTheUser: 0, decryptedInNewStore: nil, salvage: [], receipts: [], receiptStatuses: [], newestReceipt: "", carried: [],
                ledgerViolations: mac.ledger.violations)
        }
        return try ran.outcome.get()
    }

    /// The guest joins Bob's encrypted and plain rooms, decrypts his message, reads the plain room to its newest message,
    /// and upgrades on a server that answers for another device.
    static func anotherDevice(guest: GuestSeed, bob: InProcessPeer, on mac: LifecycleMac) async throws -> ElsewhereRound {
        let ran = try await mac.incarnation { life -> ElsewhereRound in
            let app = try await life.launch(.app)
            try await app.settle(owning: guest.key)
            let encrypted = try await bob.createRoom(inviting: [guest.model.userId], encrypted: true)
            let plain = try await bob.createRoom(inviting: [guest.model.userId], encrypted: false)
            try await app.settle()
            try await InterruptedUpgrade.submit(MembershipCommand(room: encrypted, action: .join(via: [])), in: encrypted, as: guest.key, app: app)
            try await InterruptedUpgrade.submit(MembershipCommand(room: plain, action: .join(via: [])), in: plain, as: guest.key, app: app)
            _ = try await bob.sync()
            let secret = try await bob.send(text: Self.secret, in: encrypted)
            _ = try await bob.send(text: "older", in: plain)
            let newest = try await bob.send(text: "newest", in: plain)
            try await app.settle()
            let decryptedByGuest = try await Self.decrypted(secret, in: guest.key, app: app)
            try await InterruptedUpgrade.markRead(newest, in: plain, as: guest.key, app: app)
            let outcome = await app.upgrade.attempt(guest.key, password: LifecycleMac.password, responder: ModelTokenAnswer())
            let rowsAfterAttempt = try await app.registry.accounts()
            guard let created = rowsAfterAttempt.first(where: { $0.replaces == .replacing(guest.key) })?.key else {
                throw LifecycleFailure.unexpected("no row replaces the guest after \(RemovalWords.describe(outcome))")
            }
            try await app.settle {
                let carried = try await InterruptedUpgrade.carried(into: created, in: app)
                let salvage = try await Self.salvage(in: created, app: app)
                return !carried.isEmpty && !InterruptedUpgrade.receipts(in: mac.server.exchanges).isEmpty && salvage.allSatisfy { $0.hasSuffix(" done") }
                    && !salvage.isEmpty
            }
            let rows = try await app.registry.accounts()
            let decryptedInNewStore = try await Self.decrypted(secret, in: created, app: app)
            let salvage = try await Self.salvage(in: created, app: app)
            let carried = try await InterruptedUpgrade.carried(into: created, in: app)
            let receipts = InterruptedUpgrade.receipts(in: mac.server.exchanges)
            try await app.quit()
            return ElsewhereRound(
                outcome: RemovalWords.describe(outcome), guestRow: "", otherRows: [], otherUserDiffers: false, rowsOfTheGuestsUser: 0,
                decryptedByGuest: decryptedByGuest, replacing: rows.first { $0.key == created }, guestStage: rows.first { $0.key == guest.key }?.stage,
                ownableRowsOfTheUser: rows.filter { $0.userId == guest.model.userId && $0.stage.isOwnable }.count,
                decryptedInNewStore: decryptedInNewStore, salvage: salvage, receipts: receipts.map(\.target), receiptStatuses: receipts.map(\.status),
                newestReceipt: "\(plain.rawValue) \(newest.rawValue)", carried: carried, ledgerViolations: mac.ledger.violations)
        }
        return try ran.outcome.get()
    }

    /// The body `account`'s store holds for `event`'s decryption, nil while it holds none.
    private static func decrypted(_ event: EventId, in account: AccountKey, app: LifecycleProcess) async throws -> String? {
        try await app.owner(of: account).readers.read { snapshot throws(StoreFailure) in try EngineProbes.decryptedBody(event, snapshot) }.value
    }

    /// `account`'s `retired_salvage` rows as `source state`.
    private static func salvage(in account: AccountKey, app: LifecycleProcess) async throws -> [String] {
        try await app.owner(of: account).readers.read { snapshot throws(StoreFailure) in try snapshot.query(SalvageRows.all, NoBindings()) }.value
    }
}

/// The new store's salvage records.
private enum SalvageRows: StoreQuery {
    /// Every one.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// `source state`.
    typealias Row = String

    /// The SQL; state 2 is `done`.
    var sql: StaticString {
        "SELECT source_key || ' ' || CASE state WHEN 2 THEN 'done' ELSE CAST(state AS TEXT) END FROM retired_salvage ORDER BY source_key"
    }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
