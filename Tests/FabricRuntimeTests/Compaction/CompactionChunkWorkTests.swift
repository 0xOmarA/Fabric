import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// DC 17 "Job chunk transaction" (backbone 9.1, signpost `job.chunk`) for the compaction job, as counted work
/// (docs/TESTING.md rule 4): every chunk of eviction, forgotten-room deletion, pruning, vacuum or maintenance handles
/// at most the policy's rows, so no chunk holds the writer in proportion to a room's history, and a run larger than
/// a chunk takes several chunks.
@Suite(.scratchDirectory)
struct CompactionChunkWorkTests {
    /// Events evicted per chunk at most.
    static let eventsPerChunk = 4
    /// Rows deleted or rewritten per chunk at most.
    static let rowsPerChunk = 8

    /// A room of 34 read messages evicted down to its newest 10 beside a forgotten room of 12 messages, with a 1-byte
    /// budget and chunks of at most 4 events and 8 rows (production's 200 and 500 scaled down, so the run of the
    /// bench's 5,600-message room becomes one of a few dozen rows): the run takes at least 8 chunk transactions, no
    /// chunk reports more than 8 rows, the room keeps its newest 10 messages and the forgotten room none.
    @Test func everyCompactionChunkHandlesAtMostThePolicysRows() async throws {
        // Arrange
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(2))
        let history = try RoomId("!history:example.org")
        let forgotten = try RoomId("!history-gone:example.org")
        try await store.join(history)
        try await store.join(forgotten)
        let events = try await store.history(34, prefix: "h", in: history)
        try await store.history(12, prefix: "g", in: forgotten)
        try await store.read(upTo: events[33], in: history)
        try await store.endGapWork()
        try await store.forget(forgotten)
        let job = store.job(policy: CompactionStore.policy(kept: 10, eventsPerChunk: Self.eventsPerChunk, rowsPerChunk: Self.rowsPerChunk))

        // Act
        let chunks = try await store.drainMeasuring(job)
        let kept = try await store.count(.messages, in: history)
        let left = try await store.count(.messages, in: forgotten)

        // Assert
        let reported = chunks.map(\.processedRows)
        #expect(chunks.count >= 8, "\(reported)")
        #expect(reported.allSatisfy { $0 <= Self.rowsPerChunk }, "\(reported)")
        #expect(chunks.contains { $0.forgotten == .roomWaiting && $0.processedRows > 0 }, "\(chunks)")
        #expect(kept == 10)
        #expect(left == 0)
        await store.release()
    }
}
