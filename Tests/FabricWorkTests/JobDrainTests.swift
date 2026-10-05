import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// Deferred jobs: drain policies, priorities and stale chunks (backbone 4.1, 6.3, 10.3; DC 5.5).
@Suite(.scratchDirectory) struct JobDrainTests {
    /// The more urgent job drains completely before the less urgent one starts, two marks per chunk, until no
    /// marks remain.
    @Test func jobsDrainInPriorityOrderUntilNoMarksRemain() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let owner = try await fixture.owner()
        var jobs = DeferredJobRegistry()
        try jobs.register(MarkDrainJob<LowJob>(beforeCommit: .nothing))
        try jobs.register(MarkDrainJob<UrgentJob>(beforeCommit: .nothing))
        try await addMarks(LowJob.name, count: 3, owner: owner)
        try await addMarks(UrgentJob.name, count: 3, owner: owner)
        let drain = JobDrain(writer: owner.writer, readers: owner.readers, jobs: jobs, role: .agent)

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
        let fixture = try WorkFixture.fresh()
        let owner = try await fixture.owner()
        var jobs = DeferredJobRegistry()
        try jobs.register(MarkDrainJob<AppOnlyJob>(beforeCommit: .nothing))
        try await addMarks(AppOnlyJob.name, count: 3, owner: owner)
        let agent = JobDrain(writer: owner.writer, readers: owner.readers, jobs: jobs, role: .agent)
        let app = JobDrain(writer: owner.writer, readers: owner.readers, jobs: jobs, role: .app)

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
        let fixture = try WorkFixture.fresh()
        let owner = try await fixture.owner()
        let lateMark = OneShot {
            _ = try? await owner.write { txn throws(StoreFailure) in
                try JobMarks.add(job: UrgentJob.name, item: Array("late".utf8), priority: MarkPriority(9), in: &txn)
            }
        }
        var jobs = DeferredJobRegistry()
        try jobs.register(MarkDrainJob<UrgentJob>(beforeCommit: lateMark))
        try await addMarks(UrgentJob.name, count: 2, owner: owner)
        let drain = JobDrain(writer: owner.writer, readers: owner.readers, jobs: jobs, role: .agent)

        // Act
        let report = try await drain.drainAvailable()

        // Assert
        #expect(report.staleChunks == [UrgentJob.name])
        #expect(report.chunks == [UrgentJob.name, UrgentJob.name])
        #expect(try await markCount(UrgentJob.name, owner: owner) == 0)
    }
}
