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
    /// The newest events the eviction keeps.
    static let kept = 4

    /// A room of 16 read messages evicted down to its newest 4 beside a forgotten room of 12 messages, with a 1-byte
    /// budget and chunks of at most 4 events and 8 rows (production's 200 and 500 scaled down, so the run of the
    /// bench's 5,600-message room becomes one of a few dozen rows): the run takes at least 8 chunk transactions, no
    /// chunk reports more than 8 rows, the room keeps its newest 4 messages and the forgotten room none. The 12 older
    /// messages arrive in pages of 4, so the eviction takes a page per chunk (3 chunks) and the forgotten room's rows
    /// take several chunks of their own; the newest 4 and the forgotten room's messages arrive in one batch each, so the
    /// store takes 10 commits before the run.
    @Test func everyCompactionChunkHandlesAtMostThePolicysRows() async throws {
        // Arrange
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(Int64(Self.eventsPerChunk)))
        let history = try RoomId("!history:example.org")
        let forgotten = try RoomId("!history-gone:example.org")
        try await store.join(history)
        try await store.join(forgotten)
        try await store.history(12, prefix: "h", in: history)
        let newest = try await store.history(Self.kept, prefix: "k", in: history, batch: Self.kept)
        try await store.history(12, prefix: "g", in: forgotten, batch: 12)
        try await store.read(upTo: newest[Self.kept - 1], in: history)
        try await store.endGapWork()
        try await store.forget(forgotten)
        let job = store.job(policy: CompactionStore.policy(kept: Self.kept, eventsPerChunk: Self.eventsPerChunk, rowsPerChunk: Self.rowsPerChunk))

        // Act
        let chunks = try await store.drainMeasuring(job)
        let kept = try await store.count(.messages, in: history)
        let left = try await store.count(.messages, in: forgotten)

        // Assert
        let reported = chunks.map(\.processedRows)
        #expect(chunks.count >= 8, "\(reported)")
        #expect(reported.allSatisfy { $0 <= Self.rowsPerChunk }, "\(reported)")
        #expect(chunks.contains { $0.forgotten == .roomWaiting && $0.processedRows > 0 }, "\(chunks)")
        #expect(kept == Int64(Self.kept))
        #expect(left == 0)
        await store.release()
    }
}
