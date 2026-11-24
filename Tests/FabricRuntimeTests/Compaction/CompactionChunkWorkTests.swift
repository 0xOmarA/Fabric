import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// DC 17 "Job chunk transaction" (backbone 9.1, signpost `job.chunk`) for the compaction job, as counted work
/// (docs/TESTING.md rule 4): every chunk of forgotten-room deletion, pruning, vacuum or maintenance handles at most the
/// policy's rows, so no chunk holds the writer in proportion to a room's history, and a run larger than a chunk takes
/// several chunks.
@Suite(.scratchDirectory)
struct CompactionChunkWorkTests {
    /// Messages per sync batch.
    static let batch = 4
    /// Rows deleted or rewritten per chunk at most.
    static let rowsPerChunk = 8

    /// A room of 16 read messages beside a forgotten room of 12 messages, with a 1-byte budget and chunks of at most 8
    /// rows (production's 500 scaled down): the run takes several chunk transactions, no chunk reports more than 8 rows,
    /// the room keeps all 16 messages (nothing is evicted, however far past the budget) and the forgotten room none.
    @Test func everyCompactionChunkHandlesAtMostThePolicysRows() async throws {
        // Arrange
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(Int64(Self.batch)))
        let history = try RoomId("!history:example.org")
        let forgotten = try RoomId("!history-gone:example.org")
        try await store.join(history)
        try await store.join(forgotten)
        try await store.history(12, prefix: "h", in: history)
        let newest = try await store.history(Self.batch, prefix: "k", in: history, batch: Self.batch)
        try await store.history(12, prefix: "g", in: forgotten, batch: 12)
        try await store.read(upTo: newest[Self.batch - 1], in: history)
        try await store.endGapWork()
        try await store.forget(forgotten)
        let job = store.job(policy: CompactionStore.policy(rowsPerChunk: Self.rowsPerChunk))

        // Act
        let chunks = try await store.drainMeasuring(job)
        let kept = try await store.count(.messages, in: history)
        let left = try await store.count(.messages, in: forgotten)

        // Assert
        let reported = chunks.map(\.processedRows)
        #expect(chunks.count >= 2, "\(reported)")
        #expect(reported.allSatisfy { $0 <= Self.rowsPerChunk }, "\(reported)")
        #expect(chunks.contains { $0.forgotten == .roomWaiting && $0.processedRows > 0 }, "\(chunks)")
        #expect(kept == 16)
        #expect(left == 0)
        await store.release()
    }
}
