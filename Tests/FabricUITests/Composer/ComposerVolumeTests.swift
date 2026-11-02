import AppKit
import FabricCore
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import FabricWork
import Foundation
import Testing

/// What the composer does at volume, by counts and never by time (ES 1.8.6; docs/TESTING.md rule 4; the gating half of
/// the composer's suspended budget coverage): every send of a burst leaves the composer empty when Return returns and
/// reaches the account's inbox, and autocomplete against a large member list asks only off the main thread.
@MainActor
@Suite(.scratchDirectory)
struct ComposerVolumeTests {
    /// Ten sends in a row through the production send path each leave the composer empty when Return returns, and the
    /// inbox holds all ten commands. The composer takes the next send only once the last one is recorded, so each send
    /// meets the composer, model and inbox in the state the one before left them; ten of them show that state carries
    /// over, and more would repeat the same steps (the sixty of the wall-clock budget are a sample size, not a count).
    @Test func tenSendsInARowEachLeaveTheComposerEmptyAndAllReachTheInbox() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "sends")
        let paths = FabricPaths(root: folder)
        try FileManager.default.createDirectory(at: paths.account(ComposerFixture.account).directory, withIntermediateDirectories: true)
        let inbox = try await InboxWriter.open(paths.account(ComposerFixture.account), profile: .app, sealing: ComposerBenchKey(), modules: try .inbox)
        let submitter = InboxCommandSubmitter(
            inbox: inbox, account: ComposerFixture.account, role: .app, signals: ComposerSilentSignals(), localImports: ImportTrigger())
        let sender = SendSubmitter(submitter: submitter, submissions: OutgoingSubmissions())
        let time = ManualTimeSource()
        let controller = ComposerController(
            configuration: ComposerConfiguration(
                model: ComposerModel(room: ComposerFixture.room, sender: sender), draftKey: ComposerFixture.draftKey, drafts: RecordingDrafts(),
                suggestions: ListSuggestions(names: []), time: time.timeSource, presentation: .offscreen(SurfaceRecorder())))
        let sends = 10
        var emptyAfterReturn = 0

        // Act
        for index in 0..<sends {
            controller.textView.insertText("message **\(index)**", replacementRange: NSRange(location: NSNotFound, length: 0))
            controller.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            emptyAfterReturn += controller.textView.string.isEmpty ? 1 : 0
            await controller.sendsSettled()
        }
        let recorded = try await inbox.entries(limit: sends + 1)

        // Assert
        #expect(emptyAfterReturn == sends)
        #expect(recorded.count == sends)
        #expect(controller.notice == nil)
    }

    /// Typing 306 characters with `@` mentions against 10,000 members asks the source for suggestions, never on the
    /// main thread, and shows at most the limit.
    @Test func mentionsAgainstTenThousandMembersAreAskedOffTheMainThread() async {
        // Arrange
        let names = (0..<10_000).map { "Member\($0)" } + ["Alice", "Alfred"]
        let source = ListSuggestions(names: names)
        let fixture = ComposerControllerFixture(suggestions: source)
        let sentence = "hello @al and @mem and everyone else here "
        let text = String(repeating: sentence, count: 306 / sentence.count + 1).prefix(306)

        // Act
        fixture.type(String(text))
        await fixture.controller.autocompleteSettled()
        fixture.type(" @mem")
        await fixture.controller.autocompleteSettled()
        let shown = fixture.controller.suggestions.count

        // Assert
        #expect(text.count == 306)
        #expect(source.requestCount > 0)
        #expect(source.anyRequestOnMain == false)
        #expect(shown == 50)
    }
}
