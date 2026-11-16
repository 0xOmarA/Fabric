import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// Deferred jobs: drain policies, priorities and stale chunks (backbone 4.1, 6.3, 10.3; DC 5.5).
@Suite(.scratchDirectory) struct JobDrainTests {
    /// The more urgent job drains completely before the less urgent one starts, two marks per chunk, until no
    /// marks remain.
    @Test func jobsDrainInPriorityOrderUntilNoMarksRemain() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let owner = try await fixture.owner()
        var jobs = DeferredJobRegistry()
        try jobs.register(MarkDrainJob<LowJob>(beforeCommit: .nothing))
        try jobs.register(MarkDrainJob<UrgentJob>(beforeCommit: .nothing))
        try await addMarks(LowJob.name, count: 3, owner: owner)
        try await addMarks(UrgentJob.name, count: 3, owner: owner)
        let drain = JobDrain(writer: owner.writer, readers: owner.readers, jobs: jobs, role: .agent, time: ManualTimeSource().timeSource)

        // Act
        let report = try await drain.drainAvailable()

        // Assert
        #expect(report.chunks == [UrgentJob.name, UrgentJob.name, LowJob.name, LowJob.name])
        #expect(try await markCount(UrgentJob.name, owner: owner) == 0)
        #expect(try await markCount(LowJob.name, owner: owner) == 0)
    }

    /// An `appOnly` job never runs in the agent role, whose drain leaves its marks alone; the app role drains it
    /// (backbone 10.3: the agent stays light).
    @Test func appOnlyJobIsNeverDrainedByTheAgentRole() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let owner = try await fixture.owner()
        var jobs = DeferredJobRegistry()
        try jobs.register(MarkDrainJob<AppOnlyJob>(beforeCommit: .nothing))
        try await addMarks(AppOnlyJob.name, count: 3, owner: owner)
        let agent = JobDrain(writer: owner.writer, readers: owner.readers, jobs: jobs, role: .agent, time: ManualTimeSource().timeSource)
        let app = JobDrain(writer: owner.writer, readers: owner.readers, jobs: jobs, role: .app, time: ManualTimeSource().timeSource)

        // Act
        let agentReport = try await agent.drainAvailable()
        let marksAfterAgent = try await markCount(AppOnlyJob.name, owner: owner)
        let appReport = try await app.drainAvailable()

        // Assert
        #expect(agentReport.chunks.isEmpty)
        #expect(marksAfterAgent == 3)
        #expect(appReport.chunks == [AppOnlyJob.name, AppOnlyJob.name])
        #expect(try await markCount(AppOnlyJob.name, owner: owner) == 0)
    }

    /// A chunk whose inputs changed between `prepareChunk` and `commit` is discarded without writing, and the
    /// drain prepares again over the current marks (backbone 6.3).
    @Test func staleChunkIsDiscardedAndItsInputsDrainedAgain() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let owner = try await fixture.owner()
        let lateMark = OneShot {
            _ = try? await owner.write { txn throws(StoreFailure) in
                try JobMarks.add(job: UrgentJob.name, item: Array("late".utf8), priority: MarkPriority(9), in: &txn)
            }
        }
        var jobs = DeferredJobRegistry()
        try jobs.register(MarkDrainJob<UrgentJob>(beforeCommit: lateMark))
        try await addMarks(UrgentJob.name, count: 2, owner: owner)
        let drain = JobDrain(writer: owner.writer, readers: owner.readers, jobs: jobs, role: .agent, time: ManualTimeSource().timeSource)

        // Act
        let report = try await drain.drainAvailable()

        // Assert
        #expect(report.staleChunks == [UrgentJob.name])
        #expect(report.chunks == [UrgentJob.name, UrgentJob.name])
        #expect(try await markCount(UrgentJob.name, owner: owner) == 0)
    }

    /// A drain cancelled while a chunk is in hand commits that chunk and starts no other (backbone 3.3, 9.1; DC 5.5):
    /// a yielding owner's teardown waits for one chunk, never for the rest of the backlog, and the remaining marks
    /// stay for the next owner. Before the drain looked at cancellation, the cancelled drain went on to commit all ten
    /// chunks of the twenty marks.
    @Test func cancelledDrainStopsAfterTheChunkInHand() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let owner = try await fixture.owner()
        let hold = ChunkHold()
        var jobs = DeferredJobRegistry()
        try jobs.register(MarkDrainJob<UrgentJob>(beforeCommit: OneShot { await hold.holdUntilReleased() }))
        try await addMarks(UrgentJob.name, count: 20, owner: owner)
        let drain = JobDrain(writer: owner.writer, readers: owner.readers, jobs: jobs, role: .agent, time: ManualTimeSource().timeSource)

        // Act
        let draining = Task { try await drain.drainAvailable() }
        await hold.waitUntilHeld()
        draining.cancel()
        hold.release()
        let report = try await draining.value

        // Assert
        #expect(report.chunks == [UrgentJob.name])
        #expect(try await markCount(UrgentJob.name, owner: owner) == 18)
    }

    /// A job is told about a chunk in `committed` only once the chunk's transaction committed (DC 5.5, CR-W8-9): the
    /// first transaction fails after the job's commit body returned, so the first drain tells the job nothing and
    /// leaves both marks; the next drain runs the body again, commits, and tells the job about that chunk once. A
    /// drain that called `committed` after a rolled-back transaction, or never, would let a job's state outside the
    /// store describe writes that never happened.
    @Test func committedRunsOnlyAfterTheChunksTransactionCommitted() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let owner = try await fixture.owner()
        let watch = CommitWatch()
        var jobs = DeferredJobRegistry()
        try jobs.register(CommitWatchingJob(record: watch))
        try await addMarks(UrgentJob.name, count: 2, owner: owner)

        // Act
        let failed = try await JobDrain(writer: owner.writer, readers: owner.readers, jobs: jobs, role: .agent, time: ManualTimeSource().timeSource, jitter: .none).drainAvailable()
        let commitsAfterFailure = watch.commits
        let marksAfterFailure = try await markCount(UrgentJob.name, owner: owner)
        let retried = try await JobDrain(writer: owner.writer, readers: owner.readers, jobs: jobs, role: .agent, time: ManualTimeSource().timeSource, jitter: .none).drainAvailable()

        // Assert
        #expect(failed.chunks.isEmpty)
        #expect(commitsAfterFailure.isEmpty)
        #expect(marksAfterFailure == 2)
        #expect(retried.chunks == [UrgentJob.name])
        #expect(watch.bodies == 2)
        #expect(watch.commits == [[Array("item0".utf8), Array("item1".utf8)]])
        #expect(try await markCount(UrgentJob.name, owner: owner) == 0)
    }

    /// A recovery ends a job's backoff (L-4: up to an hour under `maintenance`): a job whose chunk cannot reach the
    /// server backs off, a drain right after skips it, a drain after a recovery runs it at once, and a second recovery at
    /// the same moment, within 60 s of the first, leaves the new backoff running.
    @Test func aRecoveryEndsTheBackoffOnceAMinute() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let owner = try await fixture.owner()
        let attempts = Attempts()
        var jobs = DeferredJobRegistry()
        try jobs.register(UnreachableJob(attempts: attempts))
        try await addMarks(UrgentJob.name, count: 1, owner: owner)
        let recoveries = RecoveryRequests()
        let drain = JobDrain(
            writer: owner.writer, readers: owner.readers, jobs: jobs, role: .agent, time: ManualTimeSource().timeSource, jitter: .none,
            recoveries: recoveries)
        _ = try await drain.drainAvailable()
        _ = try await drain.drainAvailable()
        let whileBackingOff = attempts.count

        // Act
        recoveries.request()
        _ = try await drain.drainAvailable()
        let afterTheRecovery = attempts.count
        recoveries.request()
        _ = try await drain.drainAvailable()
        let afterTheSecondRecovery = attempts.count

        // Assert
        #expect(whileBackingOff == 1)
        #expect(afterTheRecovery == 2)
        #expect(afterTheSecondRecovery == 2)
    }
}

/// `MarkDrainJob<UrgentJob>`'s planning, with a chunk whose work never reaches the server.
private struct UnreachableJob: DeferredJob {
    /// The inner job's name.
    static var name: JobName { UrgentJob.name }
    /// The inner job's policy.
    static var drainPolicy: DrainPolicy { UrgentJob.drainPolicy }
    /// The inner job's priority.
    static var priority: JobPriority { UrgentJob.priority }

    /// The planning.
    let inner = MarkDrainJob<UrgentJob>(beforeCommit: .nothing)
    /// The chunks tried.
    let attempts: Attempts

    /// Forwards.
    func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<MarkChunk> {
        try inner.prepareChunk(snapshot)
    }

    /// Counts the try and fails it as a connection failure.
    func compute(_ plan: MarkChunk) async throws(JobFailure) -> MarkChunk {
        attempts.add()
        throw .classified(.connectivity)
    }

    /// Never reached.
    func commit(_ output: MarkChunk, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        .progressed(processed: 0)
    }
}

/// A count of tries.
private final class Attempts: Sendable {
    /// The tries.
    private let value = Mutex(0)

    /// Counts one.
    func add() {
        value.withLock { $0 += 1 }
    }

    /// The tries so far.
    var count: Int {
        value.withLock { $0 }
    }
}
