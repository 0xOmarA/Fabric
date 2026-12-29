import AppKit
import FabricAccount
import FabricComponents
import FabricCore
import FabricPresentation
import FabricRichText
import FabricStrings
import FabricSync
import Foundation
import Testing

@testable import FabricUI

/// The poll editor (DESIGN.md C44, C57 Add menu › Poll): Poll in the Add menu turns the message box into the editor in the
/// same glass (a band with "Poll", its options pull-down and ✕, then the choice fields), the text area takes the question
/// under "Ask a question", + and the tools hide, Send is tinted once there is a question and two choices, and Return or
/// Send hands the poll to the host, which answers once it is recorded. Escape removes the reply row first, then closes
/// the editor, keeping the text.
@MainActor
struct ComposerPollEditorTests {
    @Test func cancellingAPollCanBeUndoneUntilTheMessageIsSent() throws {
        let fixture = ComposerControllerFixture()
        let started = PollStarts()
        let surface = Self.surface(fixture, started: started)
        let composer = fixture.controller
        let undo = try #require(composer.textView.undoManager)
        fixture.type("Which day?")
        try Self.choosePoll(surface)
        Self.typeChoice("Monday", at: 0, in: surface)
        Self.typeChoice("Tuesday", at: 1, in: surface)
        composer.choosePollOption(.undisclosed)
        composer.choosePollOption(.multipleAnswers)
        let original = try #require(composer.pollToStart)

        composer.cancelPoll()
        #expect(composer.pollDraft == nil)
        undo.undo()
        #expect(composer.pollToStart == original)
        undo.redo()
        #expect(composer.pollDraft == nil && composer.textView.string == "Which day?")
        undo.undo()
        fixture.pressReturn()
        composer.pollStarted()
        #expect(started.polls == [original])
        #expect(!undo.canUndo && !undo.canRedo)
    }

    @Test func aPollQuestionUsesTheVisibleTextOfALinkChip() throws {
        let fixture = ComposerControllerFixture()
        let composer = fixture.controller
        let url = try LinkURL("https://example.org/guide")
        composer.textView.setDocument(RichDocument(blocks: [.paragraph([.text("Use "), .link(url, [.text(url.rawValue)]), .text("?")])]))
        composer.beginPoll()
        composer.setPollChoice(0, "Yes")
        composer.setPollChoice(1, "No")
        #expect(composer.pollToStart?.question == "Use https://example.org/guide?")
    }

    /// A surface whose host starts polls, recording each poll it was asked to start.
    static func surface(_ fixture: ComposerControllerFixture, started: PollStarts) -> ComposerSurfaceView {
        let surface = ComposerSurfaceTests.surface(fixture)
        surface.sendPoll = { _, poll in started.polls.append(poll) }
        return surface
    }

    /// The Add menu's titles now.
    static func addMenuTitles(_ surface: ComposerSurfaceView) -> [String] {
        surface.addMenu().items.map(\.title)
    }

    /// Chooses Poll in the Add menu, as a click on it does.
    static func choosePoll(_ surface: ComposerSurfaceView) throws {
        let menu = surface.addMenu()
        let index = try #require(menu.items.firstIndex { $0.title == L10n.composerAddPoll() })
        menu.performActionForItem(at: index)
        ComposerSurfaceTests.lay(surface)
    }

    /// Chooses the item titled `title` of the editor's options pull-down, as a click on it does.
    static func chooseOption(_ title: String, in surface: ComposerSurfaceView) throws {
        let menu = try #require(surface.pollRow.options.menu)
        let index = try #require(menu.items.indices.dropFirst().first { menu.items[$0].title == title })
        menu.performActionForItem(at: index)
    }

    /// Types `text` into the choice field at `index`, as the field reports a person's typing.
    static func typeChoice(_ text: String, at index: Int, in surface: ComposerSurfaceView) {
        let field = surface.pollRow.fields[index]
        field.stringValue = text
        surface.pollRow.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        ComposerSurfaceTests.lay(surface)
    }

    /// The choice fields grow one empty field after the last one typed into, up to twenty choices; only a choice after the
    /// second may be removed, never the trailing empty field, and removing keeps three fields at least.
    @Test func choiceFieldsGrowFromTheLastAndOnlyLaterChoicesAreRemovable() {
        var draft = ComposerPollDraft()

        let initial = draft.choices
        draft.setChoice(0, "Tue")
        draft.setChoice(1, "Wed")
        let afterTwo = draft.choices
        draft.setChoice(2, "Thu")
        let afterThird = draft.choices
        let removable = draft.choices.indices.map(draft.removable)
        draft.removeChoice(1)
        let afterRemovingSecond = draft.choices
        draft.removeChoice(2)
        let afterRemovingThird = draft.choices
        var full = ComposerPollDraft()
        for index in 0..<25 {
            full.setChoice(index, "Answer \(index)")
        }

        #expect(initial == ["", "", ""])
        #expect(afterTwo == ["Tue", "Wed", ""])
        #expect(afterThird == ["Tue", "Wed", "Thu", ""])
        #expect(removable == [false, false, true, false])
        #expect(afterRemovingSecond == ["Tue", "Wed", "Thu", ""])
        #expect(afterRemovingThird == ["Tue", "Wed", ""])
        #expect(full.choices.count == 20)
        #expect(full.choices.last == "Answer 19")
    }

    /// Poll is in the Add menu only while the host starts polls; choosing it shows the editor's band with three choice
    /// fields, hides + and the tools, and puts "Ask a question" in the text area; Send stays untinted until there is a
    /// question and two choices.
    @Test func addMenuPollTurnsTheBoxIntoTheEditor() throws {
        let fixture = ComposerControllerFixture()
        let started = PollStarts()
        let surface = Self.surface(fixture, started: started)
        let bare = ComposerSurfaceTests.surface(ComposerControllerFixture())

        let titles = Self.addMenuTitles(surface)
        let bareTitles = Self.addMenuTitles(bare)
        try Self.choosePoll(surface)
        let shown = (rows: surface.fillRows, plus: surface.plusButton.isHidden, placeholder: surface.placeholderField.stringValue, send: surface.sendButton.isTinted)
        fixture.type("Which day?")
        Self.typeChoice("Tuesday", at: 0, in: surface)
        let oneChoice = surface.sendButton.isTinted
        Self.typeChoice("Wednesday", at: 1, in: surface)

        #expect(titles.contains(L10n.composerAddPoll()))
        #expect(!bareTitles.contains(L10n.composerAddPoll()))
        #expect(shown.rows == [.pollQuestion, .poll(fields: 3, viewport: ComposerPollChoiceList.contentHeight(fields: 3))])
        #expect(shown.plus)
        #expect(shown.placeholder == L10n.pollEditorQuestionPlaceholder())
        #expect(!shown.send)
        #expect(!oneChoice)
        #expect(surface.sendButton.isTinted)
        #expect(!surface.pollRow.isHidden)
        #expect(surface.pollRow.fields.filter { !$0.isHidden }.map(\.placeholderString) == ["Choice 1", "Choice 2", "Choice 3"])
        #expect(!Self.addMenuTitles(surface).contains(L10n.composerAddPoll()))
        #expect(started.polls.isEmpty)
    }

    /// Return hands the poll (the question, the written choices, the options chosen in the pull-down) to the host once, and
    /// the editor stays until the host says it was recorded; then the editor closes, the question leaves the box and the
    /// reply it was written as is over. A poll the host could not record leaves the editor, its text and its reply as they
    /// were.
    @Test func returnStartsThePollAndTheEditorClosesOnceRecorded() throws {
        let fixture = ComposerControllerFixture()
        let started = PollStarts()
        let surface = Self.surface(fixture, started: started)
        _ = fixture.controller.beginReply(to: try EventId("$original:example.org"), thread: .main)
        try Self.choosePoll(surface)
        fixture.type("Which day?")
        Self.typeChoice(" Tuesday ", at: 0, in: surface)
        Self.typeChoice("Wednesday", at: 1, in: surface)
        try Self.chooseOption(L10n.pollEditorUndisclosed(), in: surface)
        try Self.chooseOption(L10n.pollEditorMultipleAnswers(), in: surface)

        fixture.pressReturn()
        fixture.pressReturn()
        let whileRecording = (started: started.polls, editor: fixture.controller.pollDraft != nil)
        fixture.controller.pollNotStarted()
        let afterFailure = (editor: fixture.controller.pollDraft != nil, text: fixture.controller.textView.string, mode: fixture.controller.model.mode)
        fixture.pressReturn()
        fixture.controller.pollStarted()
        ComposerSurfaceTests.lay(surface)

        let expected = try #require(PollStartDraft(question: "Which day?", answers: ["Tuesday", "Wednesday"], disclosure: .undisclosed, allowsMultiple: true))
        #expect(whileRecording.started == [expected])
        #expect(whileRecording.editor)
        #expect(afterFailure.editor && afterFailure.text == "Which day?")
        #expect(afterFailure.mode != fixture.controller.model.restingMode, "a poll not recorded keeps its reply")
        #expect(fixture.controller.model.mode == fixture.controller.model.restingMode, "the reply is over once the poll is recorded")
        #expect(started.polls == [expected, expected])
        #expect(fixture.controller.pollDraft == nil)
        #expect(fixture.controller.textView.string.isEmpty)
        #expect(surface.pollRow.isHidden && !surface.plusButton.isHidden)
        #expect(fixture.sender.sent.isEmpty)
    }

    /// Escape removes the reply row first, then closes the poll editor, keeping the question as the box's text; the
    /// editor's ✕ does the same as the second Escape.
    @Test func escapeRemovesTheReplyRowThenClosesTheEditor() throws {
        let fixture = ComposerControllerFixture()
        let surface = Self.surface(fixture, started: PollStarts())
        _ = fixture.controller.beginReply(to: try EventId("$original:example.org"), thread: .main)
        try Self.choosePoll(surface)
        fixture.type("Which day?")

        fixture.controller.textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        let afterFirst = (mode: fixture.controller.model.mode, editor: fixture.controller.pollDraft != nil)
        fixture.controller.textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        let afterSecond = fixture.controller.pollDraft != nil
        try Self.choosePoll(surface)
        surface.pollRow.close.performClick(nil)

        #expect(afterFirst.mode == fixture.controller.model.restingMode)
        #expect(afterFirst.editor)
        #expect(!afterSecond)
        #expect(fixture.controller.pollDraft == nil)
        #expect(fixture.controller.textView.string == "Which day?")
    }

    /// An account not offered polls (a guest on a server before v1.2) gets no Poll in the Add menu.
    @Test func aGuestWithoutPollsGetsNoPollItem() {
        let guest = ComposerControllerFixture(capabilities: LiveCapabilities(AccountCapabilities(access: .guest, versions: .unknown(.notYetLoaded))))
        let surface = Self.surface(guest, started: PollStarts())

        let titles = Self.addMenuTitles(surface)

        #expect(!titles.contains(L10n.composerAddPoll()))
    }
}

/// The polls a test's host was asked to start.
@MainActor
final class PollStarts {
    /// In order.
    var polls: [PollStartDraft] = []
}
