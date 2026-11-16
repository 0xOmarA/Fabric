import FabricAPI
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// The joined-room reconciliation after the skeleton of a continuity loss (DC 6.8, `list_joined_rooms.yaml`, rooms
/// report M3): a stored joined room the skeleton left out becomes left only when `GET /joined_rooms` no longer lists
/// it, a failed read queues a check of each absent room that asks again until it is answered, and a skeleton that names
/// every stored room asks the server nothing.
@Suite(.scratchDirectory)
struct JoinedRoomsReconciliationTests {
    /// Two stored joined rooms are missing from the skeleton and `/joined_rooms` still lists one of them: the listed
    /// room stays joined and only the other one is left.
    @Test func skeletonOmissionLeavesOnlyTheRoomsTheServerNoLongerLists() async throws {
        // Arrange
        let local = try await Self.engineWithTwoJoinedRooms()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "fresh")))
        local.server.answerJoinedRooms([Self.kept])

        // Act
        try await local.apply(through: "fresh")
        let kept = try await local.read { snapshot throws(StoreFailure) in try Self.membership(of: Self.kept, snapshot) }
        let gone = try await local.read { snapshot throws(StoreFailure) in try Self.membership(of: Self.gone, snapshot) }

        // Assert
        #expect(local.server.joinedRoomsRequests == 1)
        #expect(kept == .joined)
        #expect(gone == .left)
    }

    /// `/joined_rooms` fails after a skeleton that left both stored rooms out: both stay joined for now, and the
    /// reconciliation's one commit queues a check of each room's own membership, which asks again until the server
    /// answers (L-3).
    @Test func failedJoinedRoomsReadQueuesACheckOfEachAbsentRoom() async throws {
        // Arrange
        let probe = ContextProbe()
        let local = try await Self.engineWithTwoJoinedRooms(probes: [probe])
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "fresh")))

        // Act
        try await local.apply(through: "fresh")
        let kept = try await local.read { snapshot throws(StoreFailure) in try Self.membership(of: Self.kept, snapshot) }
        let gone = try await local.read { snapshot throws(StoreFailure) in try Self.membership(of: Self.gone, snapshot) }
        let checks = try await local.read { snapshot throws(StoreFailure) in try snapshot.query(LiveMembershipChecks.count, NoBindings()).first }

        // Assert
        #expect(local.server.joinedRoomsRequests == 1)
        #expect(kept == .joined)
        #expect(gone == .joined)
        #expect(probe.jobBeginnings(of: Self.reconciliation).count == 1)
        #expect(checks == 2)
    }

    /// The room was left on another device while the Mac slept: the skeleton after the continuity loss names only `kept`,
    /// `/joined_rooms` fails, the check of `gone` is refused once more (503), and asked again after the 2 s pause the
    /// server answers 404: `gone` is left, `kept` never was in question.
    @Test func aRoomLeftElsewhereIsLeftOnceTheCheckIsAnswered() async throws {
        // Arrange
        let local = try await Self.engineWithTwoJoinedRooms()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "fresh", joined: [Self.joinedRoom(Self.kept)])))
        local.server.failMemberStateReads(with: [.serverUnavailable(status: 503)])
        local.server.answerMemberState(nil)
        try await local.apply(through: "fresh")
        let engine = IntentEngine(
            writer: local.writer, readers: local.readers, feed: local.feed, kinds: local.kinds, conditions: AlwaysOnline(), time: local.time.timeSource,
            jitter: .none)

        // Act
        _ = try await engine.runUntilQuiescent()
        let afterTheRefusal = try await local.read { snapshot throws(StoreFailure) in try Self.membership(of: Self.gone, snapshot) }
        await local.time.advance(by: .seconds(2))
        _ = try await engine.runUntilQuiescent()
        await engine.stop()
        let gone = try await local.read { snapshot throws(StoreFailure) in try Self.membership(of: Self.gone, snapshot) }
        let kept = try await local.read { snapshot throws(StoreFailure) in try Self.membership(of: Self.kept, snapshot) }

        // Assert
        #expect(afterTheRefusal == .joined)
        #expect(gone == .left)
        #expect(kept == .joined)
        #expect(local.server.memberStateRequests == 2)
    }

    /// A guest reads each absent room's own member state instead of `/joined_rooms`: a 503 for `gone` leaves it joined
    /// for now and queues the same check, which asks again until it is answered.
    @Test func aGuestsFailedMemberStateReadQueuesACheck() async throws {
        // Arrange
        let local = try await Self.engineWithTwoJoinedRooms()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "fresh", joined: [Self.joinedRoom(Self.kept)])))
        local.server.failMemberStateReads(with: [.serverUnavailable(status: 503)])

        // Act
        try await local.start(local.parts(absentRooms: .ownMemberState)).stop(whenParkedFrom: "fresh")
        let gone = try await local.read { snapshot throws(StoreFailure) in try Self.membership(of: Self.gone, snapshot) }
        let checks = try await local.read { snapshot throws(StoreFailure) in try snapshot.query(LiveMembershipChecks.count, NoBindings()).first }

        // Assert
        #expect(local.server.joinedRoomsRequests == 0)
        #expect(local.server.memberStateRequests == 1)
        #expect(gone == .joined)
        #expect(checks == 1)
    }

    /// A skeleton that names every stored joined room leaves nothing to reconcile: no `/joined_rooms` request is sent
    /// before the stream goes on, and both rooms stay joined.
    @Test func skeletonNamingEveryStoredRoomSendsNoJoinedRoomsRequest() async throws {
        // Arrange
        let local = try await Self.engineWithTwoJoinedRooms()
        local.server.answer(
            since: nil, with: .body(SyntheticSync.response(nextBatch: "fresh", joined: [Self.joinedRoom(Self.kept), Self.joinedRoom(Self.gone)])))
        local.server.answerJoinedRooms([])

        // Act
        try await local.apply(through: "fresh")
        let kept = try await local.read { snapshot throws(StoreFailure) in try Self.membership(of: Self.kept, snapshot) }
        let gone = try await local.read { snapshot throws(StoreFailure) in try Self.membership(of: Self.gone, snapshot) }

        // Assert
        #expect(local.server.joinedRoomsRequests == 0)
        #expect(kept == .joined)
        #expect(gone == .joined)
    }

    /// The room `/joined_rooms` keeps listing in the first test.
    private static let kept = "!kept:example.org"
    /// The room the server no longer lists in the first test.
    private static let gone = "!gone:example.org"
    /// The reconciliation's commits.
    private static let reconciliation = JobName("sync.joinedRoomsReconciliation")

    /// An engine whose store holds `kept` and `gone` as joined and whose stored position was written under another live
    /// filter, so the next run starts with a continuity loss and its skeleton (`skeleton(.afterContinuityLoss)`).
    private static func engineWithTwoJoinedRooms(probes: [any Projection] = []) async throws -> LocalEngine {
        let local = try await LocalEngine.make(probes: probes)
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [joinedRoom(kept), joinedRoom(gone)])))
        try await local.apply(through: "s1")
        try await local.storePosition(token: "s1", epoch: 1, digest: Array(repeating: 7, count: 32))
        return local
    }

    /// `room` as a `rooms.join` member with its base state and the account's own join.
    private static func joinedRoom(_ room: String) -> String {
        let me = LocalEngine.me.rawValue
        return SyntheticSync.room(
            room, state: SyntheticSync.baseState(room: room, creator: me, encrypted: false) + [SyntheticSync.ownJoin(of: room, user: me)], timeline: [])
    }

    /// The account's stored membership of `room`, or nil while the store has no row for it.
    private static func membership(of room: String, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> OwnMembership? {
        guard case .interned(let nid) = try snapshot.lookup(try FixtureIDs.room(room)),
            case .known(let meta) = try RoomMetaStore.presence(of: nid, in: snapshot)
        else {
            return nil
        }
        return meta.ownMembership
    }
}

/// The live checks of an own membership.
private enum LiveMembershipChecks: StoreQuery {
    /// Their count.
    case count

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM intent WHERE kind = 'sync.verifyOwnMembership' AND state IN (1, 2, 3)" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
