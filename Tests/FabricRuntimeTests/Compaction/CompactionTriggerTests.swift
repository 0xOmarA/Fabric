import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// When the compaction job runs (DC 5.5, DC 16): commit counts and the store budget, never time, and never again
/// over budget until the store could have something new to evict.
@Suite(.scratchDirectory)
struct CompactionTriggerTests {
    /// 200 messages, the newest 10,000 kept (nothing is evictable) and a 1-byte budget: the run ends over budget and
    /// records the size it reached. More messages that grow the store by less than 5% start no run; once the store has
    /// grown 5% past that size the trigger fires again (attack R2-PERFORMANCE-07; the system variant is W13.1's).
    @Test func overLimitCompactionDoesNotRetrigger() async throws {
        // Arrange
        let store = try await CompactionStore.make()
        let room = try RoomId("!full:example.org")
        try await store.join(room)
        try await store.history(200, prefix: "o", in: room)
        try await store.read(upTo: try EventId("$o199"), in: room)
        try await store.endGapWork()
        let job = store.job(policy: CompactionStore.policy(kept: 10_000))
        try await store.drain(job)
        let record = try await store.read { snapshot throws(StoreFailure) in try CompactionRecord.read(in: snapshot) }
        guard case .overBudget(let reached, _) = record.budget else {
            Issue.record("the run did not end over budget")
            return
        }

        // Act
        try await store.syncBatches([TestEvent.message("$o200", body: "o word200", at: 1_700_000_200_000)], prefix: "o2", in: room)
        let afterSmallGrowth = try await Self.planning(of: job, in: store)
        var batch = 0
        var grown = try await Self.live(of: store)
        while grown.value < reached.value + reached.value / 20, batch < 40 {
            let events = (0..<100).map { TestEvent.message("$g\(batch)-\($0)", body: "g \(batch) word\($0)", at: 1_700_000_300_000 + Int64(batch * 100 + $0)) }
            try await store.syncBatches(events, prefix: "g\(batch)", in: room)
            batch += 1
            grown = try await Self.live(of: store)
        }
        let afterGrowth = try await Self.planning(of: job, in: store)

        // Assert
        #expect(afterSmallGrowth == nil)
        #expect(grown.value >= reached.value + reached.value / 20)
        #expect(afterGrowth == .phases)
        await store.release()
    }

    /// A store under budget whose job has not run for fewer than the policy's commits: neither a homeserver clock moved
    /// a year ahead nor a drain woken again (the agent's safety pass) starts a run, so time alone never compacts and an
    /// idle agent does nothing for it; the commits that reach the threshold do, and not one commit earlier.
    @Test func compactionIsNeverTriggeredByTime() async throws {
        // Arrange
        let store = try await CompactionStore.make()
        let room = try RoomId("!idle:example.org")
        try await store.join(room)
        let now = ServerInstant(milliseconds: 1_800_000_000_000)
        let policy = CompactionPolicy(
            keptNewestEvents: 5_000, evictableRooms: .notOpenedWithin(.seconds(30 * 86_400)), budget: .fixed(try StoreBytes(1 << 40)),
            periodCommits: 60, eventsPerChunk: 200, rowsPerChunk: 500, negativeFetchCommits: 100_000)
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
