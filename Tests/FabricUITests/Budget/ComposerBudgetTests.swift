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
    /// ES-B5 `app.typing`: typing at 30 keys/s with `@` mentions completed against 10,000 members, while store writes
    /// arrive elsewhere at 50 per second, costs at most 8 ms of main-thread time per keystroke at p99, and no
    /// autocomplete request runs on the main thread. Weaker oracle: the keystroke's main-thread time is measured
    /// around the text system's insertion and the composer's reactions in-process rather than in the bundled app, and
    /// "no store, crypto or network interval on the main thread" is checked as the source's thread and the draft
    /// store being an actor; the bundled-app scenario of the same name runs in the gui suite.
    @Test func typingStaysWithinItsKeystrokeBudget() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "typing")
        let members = ListSuggestions(names: (0..<10_000).map { "User\($0)" })
        let fixture = ComposerControllerFixture(suggestions: members)
        let others = try await DraftStore.open(folder.appending(path: "ui.sqlite"), sealing: ComposerBenchKey())
        let text = String(repeating: "hello @User12 how is **it** going ", count: 9)
        var samples: [Duration] = []
        let clock = ContinuousClock()

        // Act
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                var tick = 0
                while !Task.isCancelled {
                    let room = try RoomId("!other\(tick % 50):example.org")
                    try? await others.save(RichDocument(blocks: [.paragraph([.text("event \(tick)")])]), for: DraftKey(account: ComposerFixture.account, room: room, thread: .main))
                    tick += 1
                    try await Task.sleep(for: .milliseconds(20))
                }
            }
            let start = clock.now
            for (index, character) in text.enumerated() {
                try await clock.sleep(until: start + .milliseconds(33 * index))
                let before = clock.now
                fixture.controller.textView.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
                samples.append(clock.now - before)
            }
            group.cancelAll()
        }
        await fixture.controller.autocompleteSettled()

        // Assert
        #expect(samples.count == text.count)
        #expect(ComposerPercentile.of(samples, 0.99) < .milliseconds(8))
        #expect(members.requestCount > 0)
        #expect(!members.anyRequestOnMain)
    }

    /// ES-B6 `app.sendEcho`: from Return to the send's in-memory echo being recorded takes at most 16 ms at p95, while
    /// three parallel writers load the disk the inbox commits to (X2), because the echo never waits for the
    /// power-safe commit; the composer is empty when Return returns. Weaker oracle: the echo is taken as recorded when
    /// the send reaches the account's send submitter (which records it in memory before the inbox write), not when
    /// the timeline draws it; the bundled-app scenario of the same name runs in the gui suite.
    @Test func sendEchoStaysWithinItsBudgetUnderDiskLoad() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "echo")
        let paths = FabricPaths(root: folder)
        let inbox = try await InboxWriter.open(paths.account(ComposerFixture.account), profile: .app, sealing: ComposerBenchKey(), modules: try .inbox)
        let submitter = InboxCommandSubmitter(inbox: inbox, account: ComposerFixture.account, role: .app, signals: ComposerSilentSignals(), localImports: ImportTrigger())
        let sender = EchoTimingSender(submitter: SendSubmitter(submitter: submitter, submissions: OutgoingSubmissions()))
        let controller = ComposerController(
            configuration: ComposerConfiguration(
                model: ComposerModel(room: ComposerFixture.room, sender: sender), draftKey: ComposerFixture.draftKey, drafts: RecordingDrafts(),
                suggestions: ListSuggestions(names: [])))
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
