import AppKit
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRichText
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
    static func modal(answers: @escaping (ForwardModalAnswer) -> Void) throws -> (modal: ForwardMessageModal, comment: ComposerController, window: NSWindow) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 760), styleMask: [.titled], backing: .buffered, defer: true)
        let comment = ComposerControllerFixture().controller.makeComment()
        let subject = ForwardSubject(
            preview: MessagePreview(sender: "Ava", senderID: "@ava:example.org", time: "4:04 AM", text: "Release checklist"), room: nil, avatars: nil,
            comment: (comment, ComposerFormattingPreference()))
        let recipient = ForwardRecipient(room: destination, name: "design", face: .room(.open))
        let modal = try #require(ForwardMessageModal.show([recipient], subject: subject, in: window, answer: answers))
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

    @Test func aCommentBoldedFromTheBarForwardsFormatted() throws {
        // Arrange
        var answers: [ForwardModalAnswer] = []
        let (modal, comment, window) = try Self.modal { answers.append($0) }
        let bold = try #require(modal.card.comment?.formattingRow.cells.first)
        window.makeFirstResponder(comment.textView)

        // Act
        bold.performClick(nil)
        Self.type("ship it", into: comment)
        modal.card.forwardButton.performClick(nil)

        // Assert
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
        // Arrange
        var answers: [ForwardModalAnswer] = []
        let (_, comment, window) = try Self.modal { answers.append($0) }
        window.makeFirstResponder(comment.textView)

        // Act
        comment.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))

        // Assert
        #expect(answers == [.forward(Self.destination, comment: nil)])
    }
}
