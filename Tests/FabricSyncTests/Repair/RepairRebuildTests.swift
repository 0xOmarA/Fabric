import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Synchronization
import Testing

/// DC 6.9 `rebuild` "chunked under 50 ms with the epoch check": a `ChunkedRoomRebuild` projection is rebuilt one
/// chunk per transaction, resumed at the cursor its last chunk returned (persisted in the payload, which the
/// driver round-trips through JSON as the intent engine does), and restarted from `.start` when the room's epoch
/// moved; any other projection is rebuilt in one transaction.
@Suite(.serialized, .scratchDirectory)
struct RepairRebuildTests {
    /// A chunked projection that needs three chunks is rebuilt in three transactions, each resuming at the
    /// cursor of the one before; a whole-room projection after it is rebuilt once, in one more transaction.
    @Test func chunkedProjectionRebuildsRoomOneChunkPerTransactionFromItsCursor() async throws {
        // Arrange
        let room = try ServerRoom(tag: "rc", head: 11)
        let chunked = ChunkProbe(chunks: 3)
        let whole = WholeProbe()
        let fixture = try await PaginationFixture.make(room, projections: [chunked, whole])
        try await fixture.createRoom()
        try await fixture.applySync(try room.sync(since: nil, limit: 20, epoch: 1))
        await fixture.server.setState(ScriptedState.room(room, members: 3))
        var driver = RepairDriver(fixture)

        // Act
        try await driver.finish()

        // Assert
        #expect(driver.state == .succeeded)
        #expect(driver.transactions.filter { $0.step == .rebuild }.count == 5)
        #expect(chunked.calls() == [.start, .resume(1), .resume(2)].map { ChunkCall(room: room.room, position: $0) })
        #expect(chunked.wholeRooms().isEmpty)
        #expect(whole.rooms() == [room.room])
    }

    /// A repair whose room's epoch moves between two chunks (another repair captured the room) restarts at
    /// `capture`, and its next rebuild starts the chunked projection again from `.start`.
    @Test func epochMovedBetweenChunksRestartsRebuildFromStart() async throws {
        // Arrange
        let room = try ServerRoom(tag: "re", head: 11)
        let chunked = ChunkProbe(chunks: 2)
        let fixture = try await PaginationFixture.make(room, projections: [chunked])
        try await fixture.createRoom()
        try await fixture.applySync(try room.sync(since: nil, limit: 20, epoch: 1))
        await fixture.server.setState(ScriptedState.room(room, members: 3))
        var driver = RepairDriver(fixture)
        var other = RepairDriver(fixture)

        // Act
        while driver.transactions.filter({ $0.step == .rebuild }).isEmpty {
            try await driver.advance()
        }
        try await other.advance()
        try await driver.finish()

        // Assert
        let steps = driver.transactions.map(\.step)
        #expect(driver.state == .succeeded)
        #expect(steps.filter { $0 == .capture }.count == 2)
        #expect(steps.filter { $0 == .rebuild }.count == 5)
        #expect(chunked.calls().map(\.position) == [.start, .start, .resume(1)])
    }
}

/// One call of `ChunkProbe.rebuildChunk`.
struct ChunkCall: Sendable, Equatable {
    /// The rebuilt room.
    let room: RoomId
    /// Where the chunk started.
    let position: RoomRebuildPosition<Int64>
}

/// A chunked projection that writes nothing and finishes a room's rebuild after `chunks` chunks, numbering its
/// cursor by the chunks done; it records every call.
final class ChunkProbe: ChunkedRoomRebuild {
    /// `ChunkProbe`.
    static let name = ProjectionName("ChunkProbe")
    /// Per-room.
    static let stage = ProjectionStage.perRoom
    /// Room state.
    static let inputs: Set<InputKind> = [.roomState]
    /// Summaries.
    static let output = InputKind.summary

    /// Chunks per rebuild.
    private let chunks: Int64
    /// The chunk calls so far.
    private let log = Mutex<[ChunkCall]>([])
    /// The rooms rebuilt in one call of `rebuild`.
    private let whole = Mutex<[RoomId]>([])

    /// A probe whose rebuilds take `chunks` chunks.
    init(chunks: Int64) {
        self.chunks = chunks
    }

    /// The chunk calls so far, in order.
    func calls() -> [ChunkCall] {
        log.withLock { $0 }
    }

    /// The rooms rebuilt in one call of `rebuild`, in order.
    func wholeRooms() -> [RoomId] {
        whole.withLock { $0 }
    }

    /// Nothing to maintain.
    func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {}

    /// Records the scope's room; a repair never calls it for a chunked projection.
    func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .inside(let room) = scope.room else {
            return
        }
        whole.withLock { $0.append(room) }
    }

    /// Records the call and moves the cursor one chunk on.
    func rebuildChunk(
        of room: RoomId, from position: RoomRebuildPosition<Int64>, within budget: RoomRebuildBudget, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> RoomRebuildChunk<Int64> {
        log.withLock { $0.append(ChunkCall(room: room, position: position)) }
        let done: Int64 =
            switch position {
            case .start: 1
            case .resume(let cursor): cursor + 1
            }
        return done < chunks ? .more(done) : .finished
    }

    /// An empty digest.
    func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        ProjectionDigester().finish()
    }

    /// An empty digest.
    func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        ProjectionDigester().finish()
    }
}

/// A projection without chunks that records the rooms it rebuilt.
final class WholeProbe: Projection {
    /// `WholeProbe`.
    static let name = ProjectionName("WholeProbe")
    /// Cross-room.
    static let stage = ProjectionStage.crossRoom
    /// Summaries.
    static let inputs: Set<InputKind> = [.summary]
    /// Room-list order.
    static let output = InputKind.roomListOrder

    /// The rebuilt rooms.
    private let log = Mutex<[RoomId]>([])

    /// A probe with nothing rebuilt.
    init() {}

    /// The rebuilt rooms, in order.
    func rooms() -> [RoomId] {
        log.withLock { $0 }
    }

    /// Nothing to maintain.
    func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {}

    /// Records the scope's room.
    func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .inside(let room) = scope.room else {
            return
        }
        log.withLock { $0.append(room) }
    }

    /// An empty digest.
    func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        ProjectionDigester().finish()
    }

    /// An empty digest.
    func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        ProjectionDigester().finish()
    }
}
