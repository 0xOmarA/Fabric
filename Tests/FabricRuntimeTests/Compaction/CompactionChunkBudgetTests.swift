import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// DC 17 "Job chunk transaction: under 50 ms" (backbone 9.1, signpost `job.chunk`) for the compaction job: one chunk of
/// eviction, forgotten-room deletion, pruning, vacuum or maintenance, with every projection of the eviction registered.
/// A release-build budget, run by `scripts/test.sh bench`.
@Suite(.scratchDirectory, .serialized)
struct CompactionChunkBudgetTests {
    /// The budget of one job chunk transaction.
    static let budget = Duration.milliseconds(50)

    /// A room of 5,600 read messages evicted down to its newest 5,000 next to a forgotten room of 1,200 messages, with a
    /// 1-byte budget: every chunk of the run, each timed from the writer's begin to its commit, stays under 50 ms.
    @Test func everyCompactionChunkStaysWithinTheJobChunkBudget() async throws {
        // Arrange
        let store = try await CompactionStore.make()
        let history = try RoomId("!budget:example.org")
        let forgotten = try RoomId("!budget-gone:example.org")
        try await store.join(history)
        try await store.join(forgotten)
        let events = try await store.history(5_600, prefix: "b", in: history)
        try await store.history(1_200, prefix: "g", in: forgotten)
        try await store.read(upTo: events[5_599], in: history)
        try await store.endGapWork()
        try await store.forget(forgotten)
        let job = store.job(policy: CompactionStore.policy())

        // Act
        var durations: [Duration] = []
        while case .chunk(let plan) = try await store.read({ snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }) {
            let output = try await job.compute(plan)
            let clock = ContinuousClock()
            let start = clock.now
            _ = try await store.writer.write(.job(CompactionJob.name, TraceID.random()), context: CompactionStore.context) { txn throws(StoreFailure) in
                try job.commit(output, in: &txn)
            }
            durations.append(clock.now - start)
        }

        // Assert
        #expect(durations.count >= 8)
        #expect(durations.max() ?? .zero < Self.budget, "\(durations)")
        await store.release()
    }
}
