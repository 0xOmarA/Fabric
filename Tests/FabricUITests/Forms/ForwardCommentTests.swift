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
        #expect(viewport.height == 7 * first.frame.height)
        #expect(card.list.rows[6]?.frame.maxY == viewport.maxY)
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
