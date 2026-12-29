import AppKit
import FabricCore
import FabricJSON
import FabricPresentation
import FabricSync
import FabricUI
import Testing

/// Forward…'s comment is written in a composer made from the conversation's: the formatting bar formats it, Return
/// forwards rather than sending, and the answer carries the comment as the composer would send it.
@MainActor
@Suite
struct ForwardCommentTests {
    /// The conversation forwarded to.
    static let destination = try! RoomId("!design:example.org")

    /// A modal over a window of its own, offering `destination`, its comment written in a composer made from a room's.
    static func modal(
        others: [ForwardRecipient] = [], answers: @escaping (ForwardModalAnswer) -> Void
    ) throws -> (modal: ForwardMessageModal, comment: ComposerController, window: NSWindow) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 760), styleMask: [.titled], backing: .buffered, defer: true)
        let comment = ComposerControllerFixture().controller.makeComment()
        let subject = ForwardSubject(
            preview: MessagePreview(sender: "Ava", senderID: "@ava:example.org", time: "4:04 AM", text: "Release checklist"), room: nil, avatars: nil,
            comment: (comment, ComposerFormattingPreference()))
        let recipient = ForwardRecipient(room: destination, name: "design", face: .room(.open))
        let modal = try #require(ForwardMessageModal.show([recipient] + others, subject: subject, in: window, answer: answers))
        let card = modal.card
        card.search.stringValue = "design"
        card.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        _ = card.control(card.search, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        return (modal, comment, window)
    }

    /// Types `text` into `composer` one committed character at a time.
    static func type(_ text: String, into composer: ComposerController) {
        for character in text {
            composer.textView.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
        }
    }

    /// No wait after choosing Forward. The original responder must not
    /// inherit a recipient's name or the Return that chose it.
    @Test(arguments: [false, true])
    func typingBeforeTheListArrivesNeverSendsOrEditsTheMessage(ambiguous: Bool) throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 990, height: 790), styleMask: [.titled], backing: .buffered, defer: true)
        defer { window.orderOut(nil) }
        let writer = NSTextView(frame: NSRect(x: 20, y: 20, width: 500, height: 80))
        writer.string = "Which entrance?"
        window.contentView?.addSubview(writer)
        try #require(window.makeFirstResponder(writer))
        let comment = ComposerControllerFixture().controller.makeComment()
        let subject = ForwardSubject(
            preview: MessagePreview(sender: "Jun", senderID: "", time: "", text: "Proof"), room: nil, avatars: nil,
            comment: (comment, ComposerFormattingPreference()))
        var answers = 0
        let modal = try #require(ForwardMessageModal.show([], subject: subject, in: window) { _ in answers += 1 })
        let card = modal.card
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("design", replacementRange: editor.selectedRange())
        _ = card.control(card.search, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        let typing = try #require(window.firstResponder as? NSTextView)
        typing.insertText("At six", replacementRange: typing.selectedRange())
        var rooms = [ForwardRecipient(room: Self.destination, name: "Design", face: .room(.open))]
        if ambiguous {
            rooms.append(ForwardRecipient(room: try RoomId("!design-studio:example.org"), name: "Design studio", face: .room(.closed)))
        }
        card.offer(rooms, message: subject)
        #expect(writer.string == "Which entrance?" && answers == 0)
        #expect(window.firstResponder === comment.textView && comment.textView.string == "At six")
        #expect(card.chosen?.room == (ambiguous ? nil : Self.destination))
        #expect(card.forwardButton.isEnabled == !ambiguous)
        #expect(card.search.stringValue == (ambiguous ? "design" : ""))
        modal.close(.cancelled)
        #expect(window.firstResponder === writer)
    }

    /// A long directory still has a complete keyboard path without loading every avatar.
    @Test func upImmediatelyAfterTypingRevealsTheLastRecipient() throws {
        let people = try (0..<1_000).map { index in
            ForwardRecipient(room: try RoomId("!room\(index):example.org"), name: "Team \(index)", face: .room(.open))
        }
        let (modal, _, window) = try Self.modal(others: people) { _ in }
        defer { window.orderOut(nil) }
        let card = modal.card
        card.search.stringValue = "Team"
        card.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        card.layoutSubtreeIfNeeded()
        #expect(card.list.shown.count == 1_000)
        #expect(card.list.rows.count <= 10)
        #expect(card.list.rows[0]?.isHighlighted == true)
        let first = try #require(card.list.rows.first { $0.key == 0 }?.value)
        let scroller = try #require(first.enclosingScrollView)
        let viewport = scroller.contentView.bounds
        let visible = Int(viewport.height / first.frame.height)
        #expect(visible >= 3 && card.list.rows[visible - 1]?.frame.maxY == viewport.maxY)
        let preview = card.convert(card.preview.bounds, from: card.preview)
        #expect(card.list.frame.maxY < preview.minY && card.list.frame.minY > card.box.frame.maxY)
        _ = card.control(card.search, textView: NSTextView(), doCommandBy: #selector(NSResponder.moveUp(_:)))
        #expect(card.list.highlighted == 999)
        #expect(card.list.rows[999]?.isHighlighted == true)
        #expect(card.list.rows[999]?.frame.maxY == scroller.contentView.bounds.maxY)
        #expect(!card.list.rows.keys.contains(0))
        #expect(card.list.rows.count <= 10)
        _ = card.control(card.search, textView: NSTextView(), doCommandBy: #selector(NSResponder.moveDown(_:)))
        #expect(card.list.rows[0]?.isHighlighted == true)
        #expect(!card.list.rows.keys.contains(999))
    }

    @Test func longAddressesRemainDistinctInTheListAndAfterChoosing() throws {
        let french = try RoomId("!french:example.org")
        let arabic = try RoomId("!arabic:example.org")
        let labels = RoomListItem.addressLabels([
            french: "#publications-autumn-print-fr:example.org", arabic: "#publications-autumn-print-ar:example.org",
        ], own: try UserId("@editor:example.org"))
        let recipients = [french, arabic].map {
            ForwardRecipient(room: $0, name: "Production proofs", face: .room(.closed), identity: labels[$0])
        }
        let (modal, _, window) = try Self.modal(others: recipients) { _ in }
        defer { window.orderOut(nil) }
        window.setContentSize(NSSize(width: 481, height: 501))
        let card = modal.card
        for (index, language) in ["fr", "ar"].enumerated() {
            card.search.stringValue = "autumn-print"
            card.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
            window.layoutIfNeeded()
            let row = try #require(card.list.rows[index])
            let name = try #require(row.subviews.compactMap { $0 as? NSTextField }.first)
            let address = try #require(recipients[index].identity?.full)
            #expect(name.stringValue.contains("Production proofs") && name.stringValue.contains(language))
            #expect(name.attributedStringValue.size().width <= name.bounds.width)
            #expect(row.accessibilityLabel()?.contains(address) == true)
            card.search.stringValue = address
            card.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
            #expect(card.list.shown == [recipients[index]])
            _ = card.control(card.search, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
            window.layoutIfNeeded()
            let chip = try #require(card.box.input.chip)
            #expect(chip.titleField.stringValue.contains("Production proofs") && chip.titleField.stringValue.contains(language))
            #expect(chip.titleField.attributedStringValue.size().width <= chip.titleField.bounds.width)
            #expect(chip.accessibilityLabel()?.contains(address) == true)
            #expect(card.chosen?.room == recipients[index].room)
        }
    }

    @Test func aPressCanLeaveARecipientWithoutChangingTheDestination() throws {
        let other = ForwardRecipient(room: try RoomId("!next:example.org"), name: "Next", face: .room(.open))
        let (modal, _, window) = try Self.modal(others: [other]) { _ in }
        defer { modal.close(.cancelled) }
        let card = modal.card
        let chip = try #require(card.box.input.chip)
        #expect(chip.accessibilityPerformPress())
        window.layoutIfNeeded()
        let row = try #require(card.list.rows[1])
        let here = row.convert(NSPoint(x: 72, y: row.bounds.midY), to: nil)
        let away = row.convert(NSPoint(x: 72, y: -6), to: nil)
        let down = try SearchRecentCrossTests.event(.leftMouseDown, at: here, in: window)
        let release = try SearchRecentCrossTests.event(.leftMouseUp, at: here, in: window)
        #expect(window.contentView?.hitTest(here) === row)
        row.mouseDown(with: down)
        #expect(card.chosen?.room == Self.destination && !card.list.isHidden)
        row.mouseUp(with: try SearchRecentCrossTests.event(.leftMouseUp, at: away, in: window))
        #expect(card.chosen?.room == Self.destination)
        row.mouseDown(with: down)
        row.mouseUp(with: release)
        #expect(card.chosen?.room == other.room && card.list.isHidden)
    }

    @Test func pressingTheChipReopensAtTheChosenConversation() throws {
        let rooms = try (0..<40).map { index in
            ForwardRecipient(room: try RoomId("!room\(index):example.org"), name: "Room \(index)", face: .room(.closed))
        }
        let (modal, _, window) = try Self.modal(others: rooms) { _ in }
        defer { modal.close(.cancelled) }
        let card = modal.card
        card.search.stringValue = rooms[25].name
        card.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        let enter = #selector(NSResponder.insertNewline(_:))
        _ = card.control(card.search, textView: NSTextView(), doCommandBy: enter)
        window.layoutIfNeeded()
        let chip = try #require(card.box.input.chip)
        #expect(chip.accessibilityPerformPress())
        window.layoutIfNeeded()
        #expect(!card.list.isHidden && card.list.shown.count == rooms.count + 1)
        let highlighted = try #require(card.list.rows[card.list.highlighted])
        #expect(highlighted.isHighlighted && highlighted.recipient == rooms[25])
        let viewport = try #require(highlighted.enclosingScrollView?.contentView.bounds)
        #expect(viewport.contains(highlighted.frame))
        _ = card.control(card.search, textView: NSTextView(), doCommandBy: enter)
        #expect(card.chosen == rooms[25])
    }

    /// Searching for another destination suspends every way of forwarding to the old chip.
    @Test func noMatchDoesNotForwardToThePreviousSelection() throws {
        var answers: [ForwardModalAnswer] = []
        let (modal, comment, window) = try Self.modal { answers.append($0) }
        let card = modal.card
        card.search.stringValue = "nowhere"
        card.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        card.layoutSubtreeIfNeeded()
        #expect(card.list.shown.isEmpty && !card.list.isHidden && card.list.frame.height > 0)
        #expect(!card.forwardButton.isEnabled)
        _ = card.control(card.search, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        window.makeFirstResponder(comment.textView)
        comment.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(modal.isShown && answers.isEmpty)
        card.search.stringValue = ""
        card.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        #expect(card.forwardButton.isEnabled)
        card.forwardButton.performClick(nil)
        #expect(answers == [.forward(Self.destination, comment: nil)])
    }

    /// Changing the window width on an open card keeps the complete preview column and footer inside it.
    @Test func openForwardCardTracksAWindowResize() throws {
        let (modal, _, window) = try Self.modal { _ in }
        defer { modal.close(.cancelled) }
        let card = modal.card
        let fullWidth = card.frame.width
        for size in [NSSize(width: 472, height: 480), NSSize(width: 925, height: 780)] {
            window.setContentSize(size)
            window.layoutIfNeeded()
            #expect(modal.scrim.bounds.insetBy(dx: 15, dy: 15).contains(card.frame))
            #expect(card.bounds.contains(card.closeButton.frame))
            #expect(card.bounds.contains(card.forwardButton.frame))
            #expect(card.bounds.contains(card.copyLinkButton.frame))
            #expect(abs(card.frame.midX - modal.scrim.bounds.midX) <= 0.5)
        }
        #expect(card.frame.width == fullWidth)
    }

    @Test(arguments: [NSSize(width: 470, height: 480), NSSize(width: 481, height: 501), NSSize(width: 687, height: 539)])
    func aShortWindowStillShowsTheMessageBeingForwarded(_ size: NSSize) throws {
        let (modal, comment, window) = try Self.modal { _ in }
        defer { modal.close(.cancelled) }
        let card = modal.card
        let box = try #require(card.comment)
        box.formatting.shown = true
        window.makeFirstResponder(comment.textView)
        Self.type("Use the blue cover", into: comment)
        let selected = NSRange(location: 8, length: 4)
        comment.textView.setSelectedRange(selected)
        window.setContentSize(size)
        window.layoutIfNeeded()
        let visible = card.preview.visibleRect
        #expect(visible.height >= card.preview.bounds.height - 1)
        let viewport = try #require(comment.textView.enclosingScrollView)
        #expect(viewport.contentSize.height >= 2 * ComposerLayout.lineHeight)
        #expect(!box.formattingRow.frame.intersects(box.mentionButton.frame))
        #expect(box.bounds.contains(box.formattingRow.frame))
        #expect(card.bounds.contains(card.forwardButton.frame))
        #expect(window.firstResponder === comment.textView && comment.textView.selectedRange() == selected)
        let top = card.frame.minY
        card.refreshMessage(nil)
        #expect(card.frame.minY == top)
    }

    @Test func aCommentBoldedFromTheBarForwardsFormatted() throws {
        var answers: [ForwardModalAnswer] = []
        let (modal, comment, window) = try Self.modal { answers.append($0) }
        let bold = try #require(modal.card.comment?.formattingRow.cells.first)
        window.makeFirstResponder(comment.textView)

        bold.performClick(nil)
        Self.type("ship it", into: comment)
        modal.card.forwardButton.performClick(nil)

        guard case .forward(let room, let message?) = answers.first else {
            Issue.record("answered \(answers)")
            return
        }
        #expect(room == Self.destination)
        #expect(message.content["format"] == .string("org.matrix.custom.html"))
        #expect(message.content["formatted_body"] == .string("<strong>ship it</strong>"))
        #expect(message.content["msgtype"] == .string("m.text"))
    }

    @Test func returnInTheCommentForwardsAndAnEmptyCommentSendsNone() throws {
        var answers: [ForwardModalAnswer] = []
        let (_, comment, window) = try Self.modal { answers.append($0) }
        window.makeFirstResponder(comment.textView)

        comment.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))

        #expect(answers == [.forward(Self.destination, comment: nil)])
    }

    @Test func aChangedMessageNeedsReviewWithoutLosingTheCommentOrDestination() throws {
        var answers: [ForwardModalAnswer] = []
        let (modal, comment, window) = try Self.modal { answers.append($0) }
        defer { window.orderOut(nil) }
        window.makeFirstResponder(comment.textView)
        Self.type("Please check", into: comment)
        comment.textView.setSelectedRange(NSRange(location: 7, length: 5))
        let edit = ForwardSubject(
            preview: MessagePreview(sender: "Ava", senderID: "@ava:example.org", time: "4:04 AM", text: "Hold printing"), room: nil, avatars: nil)
        modal.card.refreshMessage(edit)
        #expect(window.firstResponder === comment.textView)
        #expect(comment.textView.selectedRange() == NSRange(location: 7, length: 5))
        #expect(modal.card.preview.accessibilityLabel()?.contains("Hold printing") == true)
        comment.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(answers.isEmpty && modal.isShown)
        modal.card.forwardButton.performClick(nil)
        guard case .forward(Self.destination, let message?) = answers.first else {
            Issue.record("The reviewed message did not reach the selected destination")
            return
        }
        #expect(message.content["body"] == "Please check")
        #expect(answers.count == 1)
    }

    @Test func aRemovedOriginalCannotSendEvenAfterEditingTheRecipient() throws {
        var answers: [ForwardModalAnswer] = []
        let (modal, comment, window) = try Self.modal { answers.append($0) }
        defer { modal.close(.cancelled); window.orderOut(nil) }
        Self.type("Please check", into: comment)
        modal.card.refreshMessage(nil)
        let field = modal.card.search
        field.stringValue = "des"
        modal.card.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        _ = modal.card.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        comment.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(!modal.card.forwardButton.isEnabled && modal.card.preview.isHidden)
        #expect(answers.isEmpty && modal.isShown)
        #expect(comment.textView.string == "Please check")
    }
}
