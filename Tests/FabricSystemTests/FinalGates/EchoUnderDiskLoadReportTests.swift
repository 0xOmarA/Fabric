import FabricJSON
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// BB-A23 `echoAndPosterStayFastUnderParallelDiskLoad`, the echo's leg (backbone 9.1 "Submit to echo visible", C76,
/// attack R1-P7; PLAN W13.2): the echo of a send is drawn from the in-memory submission, so it stays fast however slow the
/// disk's power-safe commits are. A report suite (owner decision 18, docs/TESTING.md rule 4): ES-B6's `app.sendEcho`
/// runs on the bench bundle while attack X2's three parallel `dd` writers load the disk (`ParallelDiskLoad`), and the
/// echo's p95 goes into the release report beside its 16 ms target; it never fails a run. The poster's leg is
/// `PosterUnderDiskLoadReportTests` (an agent-role host's notifications under the same load, since an offline bench root
/// posts nothing).
///
/// What gates BB-A23 is counted in the normal suites: the echo is published while the submission's inbox commit is held,
/// with no sync of the TestVFS ledger before it (`SendEchoMechanismTests/tenSendsShowTheirEchoesWhileTheirInboxCommitIsHeldAndNothingIsSyncedFirst`),
/// and a reconciler pass's record makes no sync of its own while the batch that decided its adds syncs the log
/// (`ReconcilerWorkTests/eachPassRecordsWithoutASyncWhileTheBatchThatDecidedItsAddsSyncsTheLog`), so under the load no
/// record holds the owner's writer through a sync.
///
/// The test still fails when the scenario returns no echo or the load never completed a pass (the figure would then be an
/// unloaded one). Only `scripts/test.sh report --opt-in` runs it (`gui`, the bench bundle), the owner at the Mac; it is
/// skipped while the run asks for the built-in display (`.skippedUnderTheScreenRequest`), as every `gui` suite is.
@Suite(.scratchDirectory, .serialized, .enabled(if: GuiSuite.isOptedIn), .skippedUnderTheScreenRequest, .reportRun)
struct EchoUnderDiskLoadReportTests {
    /// Thirty sends in a room of 50 messages, each from Return to the refresh that shows its echo, while three writers
    /// rewrite 256 MiB files in 4 MiB blocks on the scratch volume (target p95 16 ms, as without the load).
    @Test @MainActor func echoStaysFastUnderParallelDiskLoad() async throws {
        // Arrange
        let bench = try await BenchRun.prepare(SeedPlan(rooms: 1, messagesPerRoom: 50))
        defer { bench.cleanUp() }
        let load = try ParallelDiskLoad.start(in: try TestScratch.newFolder(named: "x2-load"))

        // Act
        let line: JSONView
        do {
            line = try await bench.run("app.sendEcho")
        } catch {
            load.stop()
            throw error
        }
        let passes = load.stop()
        let echo = try BenchRun.nanoseconds(line, "echoP95")
        let samples = try BenchRun.samples(line, "echoSamples")

        // Assert
        #expect(echo > 0)
        #expect(!samples.isEmpty)
        #expect(passes > 0, "the disk load completed no pass, so the echo was measured without it")
        try ReportRun.record(
            try ReportFigure(scenario: "app.sendEcho.diskLoad", unit: .nanoseconds, samples: samples, target: FigureTarget(.p95, limit: 16_000_000)))
        try ReportRun.record(try ReportFigure(scenario: "app.sendEcho.diskLoad.passes", unit: .count, samples: [Int64(passes)]))
    }
}
