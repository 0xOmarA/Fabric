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
    /// A store under budget whose job has not run for fewer than the policy's commits: neither a homeserver clock moved
    /// a year ahead nor a drain woken again (the agent's safety pass) starts a run, so time alone never compacts and an
    /// idle agent does nothing for it; the commits that reach the threshold do, and not one commit earlier.
    @Test func compactionIsNeverTriggeredByTime() async throws {
        // Arrange
        let store = try await CompactionStore.make()
        let room = try RoomId("!idle:example.org")
        try await store.join(room)
        let now = ServerInstant(milliseconds: 1_800_000_000_000)
        let policy = CompactionPolicy(budget: .fixed(try StoreBytes(1 << 40)), periodCommits: 60, rowsPerChunk: 500, negativeFetchCommits: 100_000)
        let later = now.advanced(by: .seconds(365 * 86_400))
        let drainNow = try Self.drain(store.job(policy: policy, now: now), store: store)
        let drainLater = try Self.drain(store.job(policy: policy, now: later), store: store)

        // Act
        let idleNow = try await drainNow.drainAvailable()
        let idleLater = try await drainLater.drainAvailable()
        let idleLaterAgain = try await drainLater.drainAvailable()
        let committed = try await store.read { snapshot throws(StoreFailure) in try snapshot.storeMeta().commitSeq.value }
        try await store.commitEmpty(Int(60 - committed - 1))
        let oneShort = try await drainLater.drainAvailable()
        try await store.commitEmpty(1)
        let afterCommits = try await drainLater.drainAvailable()

        // Assert
        #expect(!idleNow.chunks.contains(CompactionJob.name))
        #expect(!idleLater.chunks.contains(CompactionJob.name))
        #expect(!idleLaterAgain.chunks.contains(CompactionJob.name))
        #expect(committed < 59)
        #expect(!oneShort.chunks.contains(CompactionJob.name))
        #expect(afterCommits.chunks.contains(CompactionJob.name))
        await store.release()
    }

    /// The job's next chunk now, or `nil` when it reports drained.
    private static func planning(of job: CompactionJob, in store: CompactionStore) async throws -> CompactionPlan? {
        let planning = try await store.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
        guard case .chunk(let plan) = planning else {
            return nil
        }
        return plan
    }

    /// Syncs batches of `size` messages into `room` until the store's live bytes satisfy `done` (at most 160 batches,
    /// so a store that never grows ends the loop and fails the test's assertions); `batches` numbers the batches across
    /// calls so every message has its own ID. Returns the live bytes reached.
    private static func grow(
        _ store: CompactionStore, in room: RoomId, batchesOf size: Int, counting batches: inout Int, until done: (StoreBytes) -> Bool
    ) async throws -> StoreBytes {
        var live = try await Self.live(of: store)
        var added = 0
        while !done(live), added < 160 {
            let batch = batches
            let events = (0..<size).map { TestEvent.message("$g\(batch)-\($0)", body: "g \(batch) word\($0)", at: 1_700_000_300_000 + Int64(batch * 100 + $0)) }
            try await store.syncBatches(events, prefix: "g\(batch)", in: room)
            batches += 1
            added += 1
            live = try await Self.live(of: store)
        }
        return live
    }

    /// The store's live bytes now.
    private static func live(of store: CompactionStore) async throws -> StoreBytes {
        try await store.read { snapshot throws(StoreFailure) in try StoreSpace.measure(in: snapshot).live }
    }

    /// A drain in the agent's role running only `job`, on a manual clock nothing advances and without jitter: a
    /// failed chunk's backoff could only end on a clock the test moves, so a drain never waits on real time.
    private static func drain(_ job: CompactionJob, store: CompactionStore) throws -> JobDrain {
        var jobs = DeferredJobRegistry()
        try jobs.register(job)
        return JobDrain(writer: store.writer, readers: store.readers, jobs: jobs, role: .agent, time: ManualTimeSource().timeSource, jitter: .none)
    }
}
