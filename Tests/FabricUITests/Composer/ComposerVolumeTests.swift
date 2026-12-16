import AppKit
import FabricCore
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import FabricUI
import FabricWork
import Foundation
import Testing

/// What the composer does at volume, by counts and never by time (ES 1.8.6; docs/TESTING.md rule 4; the gating half of
/// the composer's suspended budget coverage): every send of a burst leaves the composer empty when Return returns and
/// reaches the account's inbox, autocomplete against a large member list asks only off the main thread, and each
/// keystroke is one reaction that asks for no layout and reaches no store (ES-B5's gating half).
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
            inbox: inbox, account: ComposerFixture.account, role: .app, signals: LocalOnlySignals(), localImports: ImportTrigger())
        let sender = SendSubmitter(submitter: submitter, submissions: OutgoingSubmissions())
        let time = ManualTimeSource()
        let controller = ComposerController(
            configuration: ComposerConfiguration(
                model: ComposerModel(room: ComposerFixture.room, sender: sender), draftKey: ComposerFixture.draftKey, drafts: RecordingDrafts(),
                suggestions: ListSuggestions(names: []), time: time.timeSource, presentation: .offscreen(SurfaceRecorder())))
        let sends = 10
        var emptyAfterSend = 0

        // Act
        for index in 0..<sends {
            controller.textView.insertText("message **\(index)**", replacementRange: NSRange(location: NSNotFound, length: 0))
            controller.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            await controller.sendsSettled()
            emptyAfterSend += controller.textView.string.isEmpty ? 1 : 0
        }
        let recorded = try await inbox.entries(limit: sends + 1)

        // Assert
        #expect(emptyAfterSend == sends)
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

    /// ES 1.8.6 rule 5, ES-B5: typing 306 characters with `@` mentions against 10,000 members while every suggestion
    /// request is held. Each keystroke is exactly one reaction, makes no layout pass, saves or deletes no draft and
    /// shows no popup, and the requests run off the main thread. Once the held answers go, only the latest query's is
    /// applied: the popup shows once, placed below the caret with one layout pass; after the draft delay the draft is
    /// saved once.
    @Test func keystrokeMakesAtMostOneLayoutPassAndNoMainActorStoreRead() async {
        // Arrange
        let answers = ClockFreeLatch()
        let source = ListSuggestions(names: (0..<10_000).map { "User\($0)" }, answeringAt: answers)
        let fixture = ComposerControllerFixture(suggestions: source)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        fixture.controller.window = window
        let sentence = "hello @User12 and everyone else here "
        let text = String(String(repeating: sentence, count: 306 / sentence.count + 1).prefix(306))
        let view = fixture.controller.textView
        var keystrokes: [KeystrokeWork] = []

        // Act
        for character in text {
            let before = KeystrokeWork(view: view, drafts: fixture.drafts)
            fixture.type(String(character))
            keystrokes.append(KeystrokeWork(view: view, drafts: fixture.drafts).since(before))
        }
        let shownWhileTyping = fixture.surfaces.events.filter { $0 == .shown(.autocompletePopup) }.count
        let afterTyping = KeystrokeWork(view: view, drafts: fixture.drafts)
        answers.open()
        await fixture.controller.autocompleteSettled()
        let answered = KeystrokeWork(view: view, drafts: fixture.drafts).since(afterTyping)
        let shown = fixture.surfaces.events.filter { $0 == .shown(.autocompletePopup) }.count
        await fixture.passDraftDelay(afterWaiting: text.count)
        await fixture.drafts.untilSaved(1)

        // Assert
        #expect(text.count == 306)
        #expect(keystrokes.allSatisfy { $0 == KeystrokeWork(reactions: 1, layoutPasses: 0, draftCalls: 0) })
        #expect(shownWhileTyping == 0)
        #expect(source.requestCount > 0)
        #expect(source.anyRequestOnMain == false)
        #expect(shown == 1)
        #expect(answered == KeystrokeWork(reactions: 0, layoutPasses: 1, draftCalls: 0))
        #expect(fixture.drafts.saves.count == 1)
        window.close()
    }
}

/// The work counted on a composer's keystroke path: its reactions, the layout passes it asked for and its calls into
/// the draft store.
struct KeystrokeWork: Equatable {
    /// Reactions to committed changes.
    let reactions: Int
    /// Layout passes the composer asked TextKit for.
    let layoutPasses: Int
    /// Draft saves and deletes.
    let draftCalls: Int

    /// The counts given.
    init(reactions: Int, layoutPasses: Int, draftCalls: Int) {
        self.reactions = reactions
        self.layoutPasses = layoutPasses
        self.draftCalls = draftCalls
    }

    /// The totals of `view` and `drafts` now.
    @MainActor
    init(view: ComposerTextView, drafts: RecordingDrafts) {
        self.init(reactions: view.statistics.reactions, layoutPasses: view.statistics.layoutPasses, draftCalls: drafts.saves.count + drafts.deletes.count)
    }

    /// The work done since `earlier`.
    func since(_ earlier: KeystrokeWork) -> KeystrokeWork {
        KeystrokeWork(reactions: reactions - earlier.reactions, layoutPasses: layoutPasses - earlier.layoutPasses, draftCalls: draftCalls - earlier.draftCalls)
    }
}
