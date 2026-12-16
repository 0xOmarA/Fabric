import AppKit
import FabricComponents
import FabricCore
import FabricJSON
import FabricProtocol
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTextLayout
import Foundation
import Testing

@testable import FabricPresentation
@testable import FabricUI

/// A poll's answers from the keyboard (DESIGN.md C44; the lead's decision of 2026-11-16, Slack's message buttons): with
/// the message chosen by the arrow keys, Tab enters its controls in reading order (each answer, then End Poll… where the
/// card offers it), Shift-Tab enters at the last and moves back, past either end and on Escape the focus returns to the
/// message. Space or Return on an answer votes, and on the person's own choice takes the vote back; moving onto an answer
/// never votes. To assistive tools the answers are radio buttons (one choice) or checkboxes (several), each with its text,
/// whether it is chosen, and its votes and share only while results show; an ended poll's answers are not controls, and
/// its winner is said. No End Poll… for someone who may not end the poll, no answer to press where they may not vote.
@MainActor
struct PollKeyboardTests {
    /// A transcript of one poll row in a window, the table holding the keyboard focus with the poll chosen by the arrows.
    @MainActor
    struct Transcript {
        /// The window.
        let window: NSWindow
        /// The table.
        let table: TimelineTableView
        /// The poll's row.
        let row: TimelineRowView
        /// What the row asked of its handler.
        let handler: PollKeyHandler
        /// Keeps the table's data.
        let source: OneRowSource

        /// A key on whatever holds the keyboard focus.
        func press(_ characters: String, code: UInt16, shift: Bool = false) throws {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: shift ? [.shift] : [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            let responder = try #require(window.firstResponder)
            responder.keyDown(with: event)
        }

        /// Tab.
        func tab() throws { try press("\t", code: 48) }
        /// Shift-Tab.
        func backTab() throws { try press("\u{19}", code: 48, shift: true) }
        /// Escape.
        func escape() throws { try press("\u{1b}", code: 53) }
        /// Space.
        func space() throws { try press(" ", code: 49) }
        /// Return.
        func pressReturn() throws { try press("\r", code: 36) }

        /// What holds the keyboard focus: the table, an answer by its ID, End Poll…, or something else.
        var focus: String {
            switch window.firstResponder {
            case let responder? where responder === table: return "message"
            case let button as PollOptionButton: return button.answer ?? "answer"
            case is PollEndButton: return "end"
            default: return "elsewhere"
            }
        }
    }

    /// A transcript of `item` under `room`, the row chosen and the table focused.
    static func transcript(_ item: TimelineItem, room: RowRoomCapabilities) throws -> Transcript {
        let handler = PollKeyHandler()
        let row = PollCardTests.row(item, room: room, handler: handler)
        let source = OneRowSource(row: row)
        let table = TimelineTableView()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: PollCardTests.width, height: 500), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: PollCardTests.width, height: 500))
        scroll.documentView = table
        table.frame = CGRect(x: 0, y: 0, width: PollCardTests.width, height: row.bounds.height)
        table.dataSource = source
        table.delegate = source
        window.contentView?.addSubview(scroll)
        table.reloadData()
        table.layoutSubtreeIfNeeded()
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        window.makeFirstResponder(table)
        let shown = try #require(table.rowView(atRow: try checkedRow(0, of: table.numberOfRows, "the transcript"), makeIfNecessary: true) as? TimelineRowView)
        shown.layoutSubtreeIfNeeded()
        return Transcript(window: window, table: table, row: shown, handler: handler, source: source)
    }

    /// Bob's open one-choice poll with Wednesday the account's counted choice.
    static func open() throws -> TimelineItem {
        try PollCardTests.poll(tally: PollCardTests.tally([1, 2, 0], own: .voted(["wed"])))
    }

    /// Tab enters the chosen poll at its first answer and walks the answers, then End Poll… on the account's own poll,
    /// then back to the message; Shift-Tab enters at End Poll… and walks back; Escape returns to the message from any
    /// answer. Nothing is voted or ended by moving, and a click votes without taking the keyboard focus: asked straight (as
    /// a click's mouse-down or a focus request asks) the answer refuses it; the control is asked rather than the window,
    /// since a refused `makeFirstResponder` would leave the window itself focused.
    @Test func tabWalksTheAnswersThenEndPollAndEscapeReturnsToTheMessage() throws {
        // Arrange
        let own = try PollCardTests.poll(tally: PollCardTests.tally([1, 2, 0], own: .voted(["wed"])), own: true)
        let transcript = try Self.transcript(own, room: try PollCardTests.room())
        var forward: [String] = []
        var backward: [String] = []
        let answer = try #require(transcript.row.pollOptionButtons.first)

        // Act
        answer.performClick(nil)
        let clickTookFocus = answer.acceptsFirstResponder || answer.becomeFirstResponder()
        let afterClick = transcript.focus
        for _ in 0..<5 {
            try transcript.tab()
            forward.append(transcript.focus)
        }
        for _ in 0..<5 {
            try transcript.backTab()
            backward.append(transcript.focus)
        }
        try transcript.tab()
        try transcript.tab()
        try transcript.escape()
        let afterEscape = transcript.focus
        transcript.window.close()

        // Assert
        #expect(!clickTookFocus, "an answer took the focus without the keyboard")
        #expect(afterClick == "message")
        #expect(forward == ["tue", "wed", "thu", "end", "message"])
        #expect(backward == ["end", "thu", "wed", "tue", "message"])
        #expect(afterEscape == "message")
        #expect(transcript.table.selectedRow == 0, "the message stays chosen")
        #expect(transcript.handler.interactions == [.vote(["tue"])], "moving voted: only the click votes")
        #expect(transcript.handler.performed.isEmpty, "moving ended the poll")
    }

    /// Space on an answer votes for it, Return on the account's own choice takes the vote back, and Space on End Poll…
    /// asks for End Poll… as the menu item does.
    @Test func spaceVotesAndReturnOnTheChoiceTakesTheVoteBack() throws {
        // Arrange
        let own = try PollCardTests.poll(tally: PollCardTests.tally([1, 2, 0], own: .voted(["wed"])), own: true)
        let transcript = try Self.transcript(own, room: try PollCardTests.room())

        // Act
        try transcript.tab()
        try transcript.space()
        try transcript.tab()
        try transcript.pressReturn()
        try transcript.tab()
        try transcript.tab()
        try transcript.space()
        transcript.window.close()

        // Assert
        #expect(transcript.handler.interactions == [.vote(["tue"]), .vote([])])
        #expect(transcript.handler.performed == [.endPoll])
    }

    /// A one-choice poll's answers are radio buttons and a several-choice poll's checkboxes, each named by its text, its
    /// value whether it is the account's choice, and its votes and share said only while results show.
    @Test func answersAreRadioButtonsOrCheckboxesWithResultsOnlyWhenShown() throws {
        // Arrange
        let single = try Self.transcript(try Self.open(), room: try PollCardTests.room())
        let multiple = try Self.transcript(
            try PollCardTests.poll(maxSelections: 2, tally: PollCardTests.tally([1, 1, 0], own: .voted(["tue", "wed"]))), room: try PollCardTests.room())
        let hidden = try Self.transcript(
            try PollCardTests.poll(disclosure: .undisclosed, tally: PollCardTests.tally([1, 2, 0], own: .voted(["wed"]))), room: try PollCardTests.room())

        // Act
        let read = { (transcript: Transcript) in
            transcript.row.pollOptionButtons.map { button in
                let element = button.cell
                return "\(element?.accessibilityRole()?.rawValue ?? "-")|\(element?.accessibilityLabel() ?? "-")|\(element?.accessibilityValue() as? Int ?? -1)|\(element?.accessibilityHelp() ?? "-")"
            }
        }
        let singleRead = read(single)
        let multipleRead = read(multiple)
        let hiddenRead = read(hidden)
        let answers = single.row.accessibilityChildren()?.compactMap { $0 as? VoiceOverGroup }.first
        let answerCount = answers?.accessibilityChildren()?.count
        let answerGroupRole = answers?.accessibilityRole()
        let answerGroupLabel = answers?.accessibilityLabel()
        [single, multiple, hidden].forEach { $0.window.close() }

        // Assert
        #expect(
            singleRead == [
                "AXRadioButton|Tuesday|0|1 vote, \u{2068}33%\u{2069}", "AXRadioButton|Wednesday|1|2 votes, \u{2068}67%\u{2069}",
                "AXRadioButton|Thursday|0|0 votes, \u{2068}0%\u{2069}",
            ])
        #expect(multipleRead.map { $0.split(separator: "|").prefix(3).joined(separator: "|") } == ["AXCheckBox|Tuesday|1", "AXCheckBox|Wednesday|1", "AXCheckBox|Thursday|0"])
        #expect(hiddenRead == ["AXRadioButton|Tuesday|0|-", "AXRadioButton|Wednesday|1|-", "AXRadioButton|Thursday|0|-"])
        #expect(answerCount == 3 && answerGroupRole == .radioGroup)
        #expect(answerGroupLabel?.isEmpty == false)
    }

    /// An ended poll's answers are not controls, Tab from it moves on as usual, and its label says the winner.
    @Test func anEndedPollHasNoControlsAndSaysItsWinner() throws {
        // Arrange
        let ended = try PollCardTests.poll(tally: PollCardTests.tally([1, 2, 0], state: .ended(by: try EventId("$end:example.org")), own: .voted(["wed"])))
        let transcript = try Self.transcript(ended, room: try PollCardTests.room())

        // Act
        let entered = transcript.row.enterPollControls(last: false)
        let label = TimelineRowDescription(item: ended, context: PollCardTests.context(try PollCardTests.room())).label
        transcript.window.close()

        // Assert
        #expect(!entered)
        #expect(transcript.row.pollOptionButtons.isEmpty)
        #expect(transcript.row.pollEndControl == nil)
        #expect(label.hasSuffix("ended, winner \u{2068}Wednesday\u{2069}"), "\(label)")
    }

    /// No control the room cannot honour: someone else's poll offers no End Poll… to a member who may not remove others'
    /// messages, and a member below the response's level gets no answer to press, so Tab finds nothing in the message;
    /// a moderator gets End Poll… on another person's poll.
    @Test func noEndPollOrAnswerWhereTheRoomRefuses() throws {
        // Arrange
        let others = try Self.open()
        let below = try PollCardTests.room(#"{"events":{"org.matrix.msc3381.poll.response":50}}"#)
        let member = try Self.transcript(others, room: try PollCardTests.room())
        let refused = try Self.transcript(others, room: below)
        let moderator = try Self.transcript(others, room: try PollCardTests.room(#"{"users":{"@me:example.org":50}}"#))

        // Act
        let memberControls = member.row.pollControls.count
        let refusedEntered = refused.row.enterPollControls(last: false)
        let moderatorEnd = moderator.row.pollEndControl != nil
        [member, refused, moderator].forEach { $0.window.close() }

        // Assert
        #expect(memberControls == 3)
        #expect(member.row.pollEndControl == nil)
        #expect(!refusedEntered)
        #expect(refused.row.pollControls.isEmpty)
        #expect(moderatorEnd)
    }
}

/// A row handler that records the actions and interactions asked of it.
@MainActor
final class PollKeyHandler: TimelineRowHandling {
    /// The actions, in order.
    private(set) var performed: [TimelineRowAction] = []
    /// The interactions, in order.
    private(set) var interactions: [RowInteraction] = []

    /// Records `action`.
    func perform(_ action: TimelineRowAction, on item: TimelineItem) {
        performed.append(action)
    }

    /// Records `interaction`.
    func interact(_ interaction: RowInteraction, on item: TimelineItem, anchor: NSView?) {
        interactions.append(interaction)
    }

    /// Opens nothing.
    func open(_ target: RegionTarget) {}

    /// Ignores focus.
    func accessibilityFocusChanged(_ row: TimelineRowID, focus: RowFocus) {}
}

/// A table data source of one row view.
@MainActor
final class OneRowSource: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    /// The row.
    let row: TimelineRowView

    /// A source of `row`.
    init(row: TimelineRowView) {
        self.row = row
    }

    /// One row.
    func numberOfRows(in tableView: NSTableView) -> Int {
        1
    }

    /// The row's height.
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        self.row.bounds.height
    }

    /// The row view.
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        self.row
    }

    /// No cell view.
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        nil
    }
}
