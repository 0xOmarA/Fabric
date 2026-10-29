import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Repair chunks are bounded by work, never by wall time (DC 6.9, CR-W13-37): an `applyState` chunk stops at its key or
/// byte bound and a `rebuild` chunk at the first batch boundary after `RoomRebuildBudget.keys` keys, so the same room
/// is cut at the same keys on every run, on any machine and under any load, and a crash injected at a chunk boundary
/// always lands on the same rows. Each test lowers the production bounds (pinned by `ProductionBoundsTests`) so that a
/// small room shows several chunks.
@Suite(.scratchDirectory)
struct RepairChunkBoundaryTests {
    /// A snapshot of 32 keys (create, 30 members, name) applied 10 keys per chunk takes four `applyState`
    /// transactions, and two repairs of identical stores take the same steps and leave the same key counts after each
    /// chunk, never more than 10 keys apart.
    @Test func snapshotChunksEndAtTheSameKeysInEveryRun() async throws {
        // Arrange
        let limits = try SnapshotChunkLimits(events: 10, bytes: 1_024 * 1_024, batch: 3)
        let first = try await SnapshotRepairRun.prepare(tag: "sa", limits: limits)
        let second = try await SnapshotRepairRun.prepare(tag: "sa", limits: limits)

        // Act
        let firstRun = try await first.run()
        let secondRun = try await second.run()

        // Assert
        let expectedSteps: [RepairStep] = [.capture, .fetchState, .applyState, .applyState, .applyState, .applyState, .replay, .rebuild, .verify]
        #expect(firstRun.steps == expectedSteps)
        #expect(secondRun == firstRun)
        #expect(firstRun.keysAfterEachChunk.last == 32)
        #expect(zip(firstRun.keysAfterEachChunk, firstRun.keysAfterEachChunk.dropFirst()).allSatisfy { $1 - $0 <= 10 })
    }

    /// A relations rebuild of a room of 363 stored events (create, 351 members, name, ten messages) with a budget of
    /// 200 keys is cut after one batch of 200 relation rows, then after the other 163 rows and 200 effective-content
    /// events, and finishes with the last 163 and the tail; rebuilding the room again from the start cuts it at the
    /// same cursors.
    @Test func relationsRebuildChunksEndAtTheSameEventsInEveryRun() async throws {
        // Arrange
        let room = try await SnapshotChunkRoom.make(members: 300)
        _ = try await room.projectionSteps(applying: SnapshotChunkRoom.chunk(room.room))
        let index = try #require(room.projections.compactMap { $0 as? RelationsIndex }.first)
        let budget = try RoomRebuildBudget(keys: 200)

        // Act
        let first = try await RebuildChunks.all(index, room: room.room.room, within: budget, writer: room.fixture.writer)
        let second = try await RebuildChunks.all(index, room: room.room.room, within: budget, writer: room.fixture.writer)

        // Assert
        #expect(first.map(RebuildChunks.phase) == ["rows", "effective", "finished"])
        #expect(second == first)
    }

    /// A summary rebuild of a room of 561 members with a budget of 400 keys walks two batches of 250 names in its
    /// first chunk (the count of keys walked carries across batches, so the chunk stops only once 500 reach the
    /// budget) and the remaining 61 in its second, on every run, and leaves the names a whole-room rebuild writes.
    @Test func summaryRebuildChunksEndAtTheSameMembersInEveryRun() async throws {
        // Arrange
        let room = try await SnapshotChunkRoom.make(members: 510)
        _ = try await room.projectionSteps(applying: SnapshotChunkRoom.chunk(room.room))
        let summary = try #require(room.projections.compactMap { $0 as? RoomSummary }.first)
        let budget = try RoomRebuildBudget(keys: 400)

        // Act
        let first = try await RebuildChunks.all(summary, room: room.room.room, within: budget, writer: room.fixture.writer)
        let second = try await RebuildChunks.all(summary, room: room.room.room, within: budget, writer: room.fixture.writer)
        let audit = try await room.summaryAudit()

        // Assert
        #expect(first.count == 2)
        #expect(first.last == .finished)
        #expect(second == first)
        #expect(audit.isEmpty, "\(audit)")
    }
}

/// One store prepared for a repair of a 32-key snapshot under given chunk limits.
private struct SnapshotRepairRun {
    /// The store, its scripted server and the repair kind.
    let fixture: PaginationFixture

    /// A store whose room the scripted `/state` describes with 30 members and a name; `tag` names the room.
    static func prepare(tag: String, limits: SnapshotChunkLimits) async throws -> SnapshotRepairRun {
        let room = try ServerRoom(tag: tag, head: 11)
        let fixture = try await PaginationFixture.make(room, snapshotLimits: limits)
        try await fixture.createRoom()
        try await fixture.applySync(try room.sync(since: nil, limit: 20, epoch: 1))
        await fixture.server.setState(ScriptedState.room(room, members: 30, name: "Chunked"))
        return SnapshotRepairRun(fixture: fixture)
    }

    /// Runs the repair to its end, step by step, reading the room's state key count after every `applyState`.
    func run() async throws -> SnapshotRepairTrace {
        var driver = RepairDriver(fixture)
        var steps: [RepairStep] = []
        var keys: [Int64] = []
        while case .running = driver.state {
            let step = driver.step
            try await driver.advance()
            steps.append(step)
            if step == .applyState {
                keys.append(try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(StateKeyCount.of, NoBindings()).first ?? 0 })
            }
        }
        return SnapshotRepairTrace(steps: steps, keysAfterEachChunk: keys, succeeded: driver.state == .succeeded)
    }
}

/// What a driven repair did.
private struct SnapshotRepairTrace: Equatable {
    /// The steps in the order they ran.
    let steps: [RepairStep]
    /// The store's state keys after each `applyState` chunk.
    let keysAfterEachChunk: [Int64]
    /// Whether the repair succeeded.
    let succeeded: Bool
}

/// Runs a chunked rebuild of one room to its end, one chunk per transaction as `sync.repairRoom` does.
private enum RebuildChunks {
    /// Every chunk's result, from `.start`, each cursor passed through JSON before the next chunk.
    static func all<Chunked: ChunkedRoomRebuild>(
        _ projection: Chunked, room: RoomId, within budget: RoomRebuildBudget, writer: FencedWriter
    ) async throws -> [RoomRebuildChunk<Chunked.RebuildCursor>] {
        var position = RoomRebuildPosition<Chunked.RebuildCursor>.start
        var chunks: [RoomRebuildChunk<Chunked.RebuildCursor>] = []
        while true {
            let from = position
            let chunk = try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
                try projection.rebuildChunk(of: room, from: from, within: budget, in: &txn)
            }
            chunks.append(chunk)
            switch chunk {
            case .finished:
                return chunks
            case .more(let cursor):
                position = .resume(try Chunked.RebuildCursor(json: try JSONDocument.parse(cursor.jsonValue().encoded()).root))
            }
        }
    }

    /// The phase a relations chunk stopped in.
    static func phase(_ chunk: RoomRebuildChunk<RelationsRebuildCursor>) -> String {
        switch chunk {
        case .finished: "finished"
        case .more(.rows): "rows"
        case .more(.rowsFinished): "rowsDone"
        case .more(.effective): "effective"
        case .more(.effectiveFinished): "effectiveDone"
        }
    }
}
