import FabricCore
@testable import FabricE2EE
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import Testing

/// When a history bundle's import stops waiting for the owners of the sessions it cannot attribute (EI 1.30, 1.21):
/// each condition of `BundleAttributionCheck` read from a real crypto store, on a snapshot and inside a write
/// transaction alike, and the in-memory hold of a waiting bundle's sessions.
@Suite(.scratchDirectory)
struct BundleAttributionTests {
    /// The room's state is not applied yet (its encryption is unknown), so its members are not followed: the import
    /// waits for it, even with the inviter's list queried.
    @Test func roomWithoutAppliedStateIsWaitedFor() async throws {
        // Arrange
        let unit = try await AttributionUnit.make(encryption: .unknown)
        try await unit.follow(unit.inviter, as: .queried)

        // Act
        let readiness = try await unit.readiness(now: unit.arrivedPlus(hours: 1))

        // Assert
        #expect(readiness == AttributionReadings(both: .waiting(.roomState)))
    }

    /// Nobody follows the inviter's device list, so its devices can never be stored: the import waits, and starts
    /// following it itself.
    @Test func unfollowedInviterIsWaitedFor() async throws {
        // Arrange
        let unit = try await AttributionUnit.make(encryption: AttributionUnit.encrypted)

        // Act
        let readiness = try await unit.readiness(now: unit.arrivedPlus(hours: 1))

        // Assert
        #expect(readiness == AttributionReadings(both: .waiting(.inviterNotFollowed)))
    }

    /// The inviter's list is followed but not queried yet, or queried and dirty again: the import waits for the query.
    @Test(arguments: [FollowedList.neverQueried, .dirty])
    func inviterListAwaitingAQueryIsWaitedFor(list: FollowedList) async throws {
        // Arrange
        let unit = try await AttributionUnit.make(encryption: AttributionUnit.encrypted)
        try await unit.follow(unit.inviter, as: list)

        // Act
        let readiness = try await unit.readiness(now: unit.arrivedPlus(hours: 1))

        // Assert
        #expect(readiness == AttributionReadings(both: .waiting(.deviceLists)))
    }

    /// The inviter's list is queried but another followed member's list still waits for its query: the import waits,
    /// since that member may own some of the sessions.
    @Test func anotherFollowedListAwaitingAQueryIsWaitedFor() async throws {
        // Arrange
        let unit = try await AttributionUnit.make(encryption: AttributionUnit.encrypted)
        try await unit.follow(unit.inviter, as: .queried)
        try await unit.follow(try UserId("@carol:fabric.test"), as: .neverQueried)

        // Act
        let readiness = try await unit.readiness(now: unit.arrivedPlus(hours: 1))

        // Assert
        #expect(readiness == AttributionReadings(both: .waiting(.deviceLists)))
    }

    /// The room's state is applied and every followed list, the inviter's among them, was queried (a `failing` list
    /// counts: its server could not answer): nothing more can name the sessions, so the wait is over.
    @Test(arguments: [FollowedList.queried, .failing])
    func queriedListsEndTheWait(list: FollowedList) async throws {
        // Arrange
        let unit = try await AttributionUnit.make(encryption: AttributionUnit.encrypted)
        try await unit.follow(unit.inviter, as: list)
        try await unit.follow(try UserId("@carol:fabric.test"), as: .queried)

        // Act
        let readiness = try await unit.readiness(now: unit.arrivedPlus(hours: 1))

        // Assert
        #expect(readiness == AttributionReadings(both: .settled))
    }

    /// Nothing is known (room state, inviter's list), yet the bundle arrived more than 48 hours ago: the wait ends
    /// there, so a bundle never waits forever; at 47 hours, and with the homeserver's clock unknown, it still waits.
    @Test func waitEndsTwoDaysAfterTheBundleArrived() async throws {
        // Arrange
        let unit = try await AttributionUnit.make(encryption: .unknown)

        // Act
        let after49Hours = try await unit.readiness(now: unit.arrivedPlus(hours: 49))
        let after47Hours = try await unit.readiness(now: unit.arrivedPlus(hours: 47))
        let clockUnknown = try await unit.readiness(now: .unknown(.notYetLoaded))

        // Assert
        #expect(after49Hours == AttributionReadings(both: .settled))
        #expect(after47Hours == AttributionReadings(both: .waiting(.roomState)))
        #expect(clockUnknown == AttributionReadings(both: .waiting(.roomState)))
    }

    /// A waiting bundle's sessions are held for its room and inviter until dropped, and only for the bundle they were
    /// decoded from: once a newer bundle from the same inviter replaced it, the held sessions are not offered for it.
    @Test func heldSessionsBelongToTheirBundleOnly() async throws {
        // Arrange
        let unit = try await AttributionUnit.make(encryption: AttributionUnit.encrypted)
        let first = try await unit.bundle()
        let held = BundleHeldCopies()
        held.keep(BundleCopies(bundle: first, copies: [], undecodable: 2))
        let replacement = try await unit.replaceBundle()

        // Act
        let forFirst = held.copies(for: first)?.undecodable
        let forReplacement = held.copies(for: replacement)?.undecodable
        held.drop(first)
        let afterDrop = held.copies(for: first)?.undecodable

        // Assert
        #expect(forFirst == 2)
        #expect(forReplacement == nil)
        #expect(afterDrop == nil)
    }
}

/// How a test leaves a followed user's device list.
enum FollowedList: Sendable, CustomTestStringConvertible {
    /// Followed, never queried.
    case neverQueried
    /// Queried, then marked dirty.
    case dirty
    /// Queried: `fresh`.
    case queried
    /// The query failed: `failing`.
    case failing

    /// The case name.
    var testDescription: String {
        switch self {
        case .neverQueried: "neverQueried"
        case .dirty: "dirty"
        case .queried: "queried"
        case .failing: "failing"
        }
    }
}

/// The readiness of one bundle read on a snapshot and inside a write transaction.
struct AttributionReadings: Sendable, Equatable {
    /// On a reader snapshot (the drain's planning).
    let snapshot: BundleAttributionReadiness
    /// Inside a write transaction (the import's commit).
    let transaction: BundleAttributionReadiness

    /// The same readiness both ways.
    init(both readiness: BundleAttributionReadiness) {
        snapshot = readiness
        transaction = readiness
    }

    /// Two readings.
    init(snapshot: BundleAttributionReadiness, transaction: BundleAttributionReadiness) {
        self.snapshot = snapshot
        self.transaction = transaction
    }
}

/// A crypto store holding one bundle from `@alice:fabric.test` for one room, received at a fixed server time, and the
/// check over room facts whose encryption the test chooses.
struct AttributionUnit: Sendable {
    /// An encrypted room's fact.
    static let encrypted = RoomEncryptionFact.encrypted(
        RoomEncryptionParameters(algorithm: .megolmV1, period: .specDefault, messages: .specDefault), downgrade: .none)
    /// When the bundle arrived.
    static let arrived = ServerInstant(milliseconds: 1_800_000_000_000)

    /// The store.
    let store: CoreUnitStore
    /// The bundle's room.
    let room: RoomId
    /// The bundle's sender.
    let inviter: UserId
    /// The check.
    let check: BundleAttributionCheck

    /// A unit whose room reads as `encryption`.
    static func make(encryption: RoomEncryptionFact) async throws -> AttributionUnit {
        let store = try await CoreUnitStore.make()
        let room = try RoomId("!history:fabric.test")
        let inviter = try UserId("@alice:fabric.test")
        try await store.write { txn throws(StoreFailure) in
            try PendingBundleStore.store(
                room: try txn.intern(room), inviter: try txn.intern(inviter), file: Array("first".utf8), receivedAt: arrived, in: &txn)
        }
        return AttributionUnit(store: store, room: room, inviter: inviter, check: BundleAttributionCheck(facts: FixedEncryption(fact: encryption)))
    }

    /// `hours` after the bundle arrived.
    func arrivedPlus(hours: Int64) -> Knowledge<ServerInstant> {
        .known(Self.arrived.advanced(by: .seconds(hours * 3_600)))
    }

    /// Follows `user`'s list and leaves it as `list` says.
    func follow(_ user: UserId, as list: FollowedList) async throws {
        try await store.write { txn throws(StoreFailure) in
            let nid = try txn.intern(user)
            _ = try TrackedUserStore.track(user, nid: nid, in: &txn)
            guard let query = try TrackedUserStore.pendingQueries(limit: 100, in: txn).first(where: { $0.nid == nid }) else {
                return
            }
            switch list {
            case .neverQueried:
                return
            case .queried:
                _ = try TrackedUserStore.recordQueried(query, validation: .never, in: &txn)
            case .dirty:
                _ = try TrackedUserStore.recordQueried(query, validation: .never, in: &txn)
                _ = try TrackedUserStore.markDirty(user, nid: nid, in: &txn)
            case .failing:
                try TrackedUserStore.recordFailure(query, in: &txn)
            }
        }
    }

    /// The bundle as stored now.
    func bundle() async throws -> PendingBundle {
        let room = room
        let inviter = inviter
        let found = try await store.write { txn throws(StoreFailure) in
            try PendingBundleStore.bundle(room: try txn.intern(room), inviter: try txn.intern(inviter), in: txn)
        }
        return try #require(found)
    }

    /// Replaces the bundle with a newer one from the same inviter and returns it.
    func replaceBundle() async throws -> PendingBundle {
        let room = room
        let inviter = inviter
        try await store.write { txn throws(StoreFailure) in
            try PendingBundleStore.store(
                room: try txn.intern(room), inviter: try txn.intern(inviter), file: Array("second".utf8),
                receivedAt: Self.arrived.advanced(by: .seconds(60)), in: &txn)
        }
        return try await bundle()
    }

    /// The check's readiness of the bundle at `now`, on a snapshot and inside a write transaction.
    func readiness(now: Knowledge<ServerInstant>) async throws -> AttributionReadings {
        let pending = try await bundle()
        let check = check
        let onSnapshot = try await store.read { snapshot throws(StoreFailure) in try check.readiness(of: pending, now: now, in: snapshot) }
        let inTransaction = try await store.write { txn throws(StoreFailure) in try check.readiness(of: pending, now: now, in: txn) }
        return AttributionReadings(snapshot: onSnapshot, transaction: inTransaction)
    }
}

/// Room facts whose every room reads as one encryption fact; nothing else is asked by the check.
struct FixedEncryption: RoomFactsSource {
    /// The fact.
    let fact: RoomEncryptionFact

    /// `fact`.
    func encryption(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomEncryptionFact { fact }
    /// `fact`.
    func encryption(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RoomEncryptionFact { fact }
    /// Not known.
    func recipients(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<ShareRecipients> {
        .unknown(.notYetLoaded)
    }
    /// Not known.
    func historyVisibility(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<HistoryVisibility> {
        .unknown(.notYetLoaded)
    }
    /// Not known.
    func ownMembership(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<OwnRoomMembership> {
        .unknown(.notYetLoaded)
    }

    /// No refresh: these fixed facts never leave a room waiting for one.
    func pendingStateRefresh(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> IntentID? {
        nil
    }
}
