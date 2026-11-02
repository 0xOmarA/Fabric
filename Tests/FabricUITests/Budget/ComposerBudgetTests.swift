import AppKit
import FabricCore
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// The composer's wall-clock budgets (ES 1.10, BB 9.1), run by `scripts/test.sh bench` from a release build.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ComposerBudgetTests {
    /// ES-B6 `app.sendEcho`: from Return to the send's in-memory echo being recorded takes at most 16 ms at p95, while
    /// three parallel writers load the disk the inbox commits to (X2), because the echo never waits for the
    /// power-safe commit; the composer is empty when Return returns. Weaker oracle: the echo is taken as recorded when
    /// the send reaches the account's send submitter (which records it in memory before the inbox write), not when
    /// the timeline draws it; the bundled-app scenario of the same name runs in the gui suite.
    @Test func sendEchoStaysWithinItsBudgetUnderDiskLoad() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "echo")
        let paths = FabricPaths(root: folder)
        try FileManager.default.createDirectory(at: paths.account(ComposerFixture.account).directory, withIntermediateDirectories: true)
        let inbox = try await InboxWriter.open(paths.account(ComposerFixture.account), profile: .app, sealing: ComposerBenchKey(), modules: try .inbox)
        let submitter = InboxCommandSubmitter(inbox: inbox, account: ComposerFixture.account, role: .app, signals: ComposerSilentSignals(), localImports: ImportTrigger())
        let sender = EchoTimingSender(submitter: SendSubmitter(submitter: submitter, submissions: OutgoingSubmissions()))
        let controller = ComposerController(
            configuration: ComposerConfiguration(
                model: ComposerModel(room: ComposerFixture.room, sender: sender), draftKey: ComposerFixture.draftKey, drafts: RecordingDrafts(),
                suggestions: ListSuggestions(names: []), time: .system, presentation: .offscreen(SurfaceRecorder())))
        let sends = 60
        let clock = ContinuousClock()

        // Act
        let measured = try await ComposerDiskLoad.around(in: folder) { () async -> SendMeasurements in
            var latencies: [Duration] = []
            var emptyAfterReturn = 0
            for index in 0..<sends {
                controller.textView.insertText("message **\(index)**", replacementRange: NSRange(location: NSNotFound, length: 0))
                let pressed = clock.now
                controller.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                emptyAfterReturn += controller.textView.string.isEmpty ? 1 : 0
                await sender.arrived.until(index + 1)
                latencies.append((sender.instants.last ?? pressed) - pressed)
                await controller.sendsSettled()
            }
            return SendMeasurements(latencies: latencies, emptyAfterReturn: emptyAfterReturn)
        }
        let recorded = try await inbox.entries(limit: sends + 1)

        // Assert
        #expect(measured.emptyAfterReturn == sends)
        #expect(recorded.count == sends)
        #expect(ComposerPercentile.of(measured.latencies, 0.95) < .milliseconds(16))
    }

    /// The send benchmark's measurements.
    struct SendMeasurements: Sendable {
        /// Return to echo, per send.
        let latencies: [Duration]
        /// Sends after which the composer was empty when Return returned.
        let emptyAfterReturn: Int
    }
}
