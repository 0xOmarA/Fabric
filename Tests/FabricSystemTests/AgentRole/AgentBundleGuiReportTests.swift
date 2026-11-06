import FabricCore
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The footprints of the bundled agent role as release-report figures (PN-P7, ES-S6, DC 2.6's data job; backbone 9.1;
/// owner decision 18, docs/TESTING.md rules 3 and 4; BB CR-W13-94, CR-W13-136): the shipped executable in its agent
/// role, started by launchd, its footprint and the dirty memory attributed to WebRTC and the UI frameworks read from
/// outside with `footprint`.
///
/// A report suite: the figures go to the release report (`ReportRun`) beside their targets (25 MB idle, 40 MB after a
/// 10,000-event catch-up and while a data job runs, 3 MB of attributed dirty memory) and never fail a run. What gates the
/// headless role is `AgentBundleGuiTests`: the class and thread censuses of the agent, its windows and activation policy,
/// and the data job run to its end. The run still fails when the agent does not reach its phases, does not map WebRTC
/// (an attributed figure of a process that never loaded it would mean nothing) or the job does not end. The bundled
/// agent runs on the system clocks, so real time passes here: only `scripts/test.sh report` with `gui --opt-in` runs it,
/// the owner at the Mac. PN-P7 runs on the production signature, the one `footprint` reads as shipped.
@Suite(.scratchDirectory, .serialized, .enabled(if: GuiSuite.isOptedIn), .reportRun)
struct AgentBundleGuiReportTests {
    /// The figures of PN-P7 (it replaces `headlessRoleFootprintStaysSmall`'s budgets): the agent's footprint idle and
    /// after a 10,000-event catch-up, against 25 MB and 40 MB, and the dirty memory attributed to WebRTC and the UI
    /// frameworks at both points, against 3 MB.
    @Test func headlessRoleFootprintReport() async throws {
        // Arrange
        let megabyte: Int64 = 1_024 * 1_024

        // Act
        let measured = try await BundledAgentScenario.with { context in
            try await context.waitUntilCaughtUp()
            let idle = try AgentFootprint.measure(try await context.root.waitForPhase(.running, build: context.bundle.build))
            context.job.stop()
            let creator = try await context.scenario.instance.registerUser(prefix: "catchup")
            let rooms = try await CatchUpRooms.create(10, scenario: context.scenario, creator: creator, user: context.account.user)
            try await CatchUpRooms.send(1_000, to: rooms, scenario: context.scenario, creator: creator)
            try context.job.start()
            let caughtUpPid = try await context.root.waitForPhase(.running, build: context.bundle.build)
            try await context.waitUntilOwning()
            try await context.waitUntilCaughtUp()
            return [idle, try AgentFootprint.measure(caughtUpPid)]
        }

        // Assert
        #expect(measured.map(\.mapsWebRTC) == [true, true])
        try ReportRun.record(
            try ReportFigure(scenario: "agent.bundledIdleBytes", unit: .bytes, samples: [measured[0].bytes], target: FigureTarget(.median, limit: 25 * megabyte)))
        try ReportRun.record(
            try ReportFigure(
                scenario: "agent.bundledAfterCatchUpBytes", unit: .bytes, samples: [measured[1].bytes], target: FigureTarget(.median, limit: 40 * megabyte)))
        try ReportRun.record(
            try ReportFigure(
                scenario: "agent.bundledAttributedDirtyBytes", unit: .bytes, samples: measured.map(\.attributedDirtyBytes),
                target: FigureTarget(.p99, limit: 3 * megabyte)))
    }

    /// The figure of DC's data job on the agent (it replaces `agentRunsDataJobWithinFootprint`'s budget): the agent's
    /// footprint sampled every half second while it runs the fixture job of a 10,000-event store to its end, against the
    /// agent's 40 MB.
    @Test func agentDataJobFootprintReport() async throws {
        // Arrange
        let megabyte: Int64 = 1_024 * 1_024

        // Act
        let samples = try await BundledAgentScenario.with(environment: ["FABRIC_DATA_JOB": "footprint"]) { context in
            _ = try await DataJobRun.startFixtureJob(context)
            let pid = try await context.root.waitForPhase(.running, build: context.bundle.build)
            var samples = [try AgentFootprint.measure(pid).bytes]
            let end = ContinuousClock.now + .seconds(600)
            while try DataJobProbe.isRunning(context.store), ContinuousClock.now < end {
                samples.append(try AgentFootprint.measure(pid).bytes)
                try await Task.sleep(for: .milliseconds(500))
            }
            return samples
        }

        // Assert
        #expect(!samples.isEmpty)
        try ReportRun.record(
            try ReportFigure(scenario: "agent.bundledDataJobBytes", unit: .bytes, samples: samples, target: FigureTarget(.p99, limit: 40 * megabyte)))
    }
}
