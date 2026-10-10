import FabricAPI
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The joined-room reconciliation after the skeleton of a continuity loss (DC 6.8, `list_joined_rooms.yaml`, rooms
/// report M3): a stored joined room the skeleton left out becomes left only when `GET /joined_rooms` no longer lists
/// it, a failed read changes nothing, and a skeleton that names every stored room asks the server nothing.
@Suite(.scratchDirectory)
struct JoinedRoomsReconciliationTests {
    /// Two stored joined rooms are missing from the skeleton and `/joined_rooms` still lists one of them: the listed
    /// room stays joined and only the other one is left.
    @Test func skeletonOmissionLeavesOnlyTheRoomsTheServerNoLongerLists() async throws {
        // Arrange
        let local = try await Self.engineWithTwoJoinedRooms()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "fresh")))
        local.server.answer(since: "fresh", with: .body(SyntheticSync.response(nextBatch: "fresh")))
        local.server.answerJoinedRooms([Self.kept])

        // Act
        try await local.sync { snapshot throws(StoreFailure) in try Self.membership(of: Self.gone, snapshot) == .left }
        let kept = try await local.read { snapshot throws(StoreFailure) in try Self.membership(of: Self.kept, snapshot) }
        let gone = try await local.read { snapshot throws(StoreFailure) in try Self.membership(of: Self.gone, snapshot) }

        // Assert
        #expect(local.server.joinedRoomsRequests == 1)
        #expect(kept == .joined)
        #expect(gone == .left)
    }

    /// `/joined_rooms` fails after a skeleton that left both stored rooms out: both stay joined and the
    /// reconciliation commits nothing, although it asked.
    @Test func failedJoinedRoomsReadLeavesEveryRoomJoinedAndCommitsNothing() async throws {
        // Arrange
        let probe = ContextProbe()
        let local = try await Self.engineWithTwoJoinedRooms(probes: [probe])
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "fresh")))
        local.server.answer(since: "fresh", with: .body(SyntheticSync.response(nextBatch: "fresh")))
        let server = local.server

        // Act
        _ = try await local.run(observer: LoopObserver(), time: .system) {
            server.requests.contains { $0.since?.rawValue == "fresh" }
        }
        let kept = try await local.read { snapshot throws(StoreFailure) in try Self.membership(of: Self.kept, snapshot) }
        let gone = try await local.read { snapshot throws(StoreFailure) in try Self.membership(of: Self.gone, snapshot) }

        // Assert
        #expect(local.server.joinedRoomsRequests == 1)
        #expect(kept == .joined)
        #expect(gone == .joined)
        #expect(probe.jobBeginnings(of: Self.reconciliation).isEmpty)
    }

    /// A skeleton that names every stored joined room leaves nothing to reconcile: no `/joined_rooms` request is sent
    /// before the stream goes on, and both rooms stay joined.
    @Test func skeletonNamingEveryStoredRoomSendsNoJoinedRoomsRequest() async throws {
        // Arrange
        let local = try await Self.engineWithTwoJoinedRooms()
        local.server.answer(
            since: nil, with: .body(SyntheticSync.response(nextBatch: "fresh", joined: [Self.joinedRoom(Self.kept), Self.joinedRoom(Self.gone)])))
        local.server.answer(since: "fresh", with: .body(SyntheticSync.response(nextBatch: "fresh")))
        local.server.answerJoinedRooms([])
        let server = local.server

        // Act
        _ = try await local.run(observer: LoopObserver(), time: .system) {
            server.requests.contains { $0.since?.rawValue == "fresh" }
        }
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
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s1")))
        try await local.sync { snapshot throws(StoreFailure) in
            let first = try membership(of: kept, snapshot)
            let second = try membership(of: gone, snapshot)
            return first == .joined && second == .joined
        }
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
