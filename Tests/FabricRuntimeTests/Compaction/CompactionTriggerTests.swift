import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// When the compaction job runs (DC 5.5, DC 16): commit counts and forgotten rooms, never time and never the store's
/// size.
@Suite(.scratchDirectory)
struct CompactionTriggerTests {
    /// Repeated drains while idle must not trigger compaction, even one commit short of the threshold.
    @Test func compactionStartsAtTheCommitThreshold() async throws {
        // Arrange
        let store = try await CompactionStore.make()
        let room = try RoomId("!idle:example.org")
        try await store.join(room)
        let policy = CompactionPolicy(budget: .fixed(try StoreBytes(1 << 40)), periodCommits: 60, rowsPerChunk: 500, negativeFetchCommits: 100_000)
        let time = ManualTimeSource()
        var jobs = DeferredJobRegistry()
        try jobs.register(store.job(policy: policy))
        let drain = JobDrain(writer: store.writer, readers: store.readers, jobs: jobs, role: .agent, time: time.timeSource, jitter: .none)

        // Act
        let idle = try await drain.drainAvailable()
        await time.advance(by: .seconds(365 * 86_400))
        let aYearLater = try await drain.drainAvailable()
        let committed = try await store.read { snapshot throws(StoreFailure) in try snapshot.storeMeta().commitSeq.value }
        try await store.commitEmpty(Int(policy.periodCommits - committed - 1))
        let oneShort = try await drain.drainAvailable()
        try await store.commitEmpty(1)
        let afterCommits = try await drain.drainAvailable()

        // Assert
        #expect(!idle.chunks.contains(CompactionJob.name))
        #expect(!aYearLater.chunks.contains(CompactionJob.name))
        #expect(committed < policy.periodCommits - 1)
        #expect(!oneShort.chunks.contains(CompactionJob.name))
        #expect(afterCommits.chunks.contains(CompactionJob.name))
        await store.release()
    }
}
