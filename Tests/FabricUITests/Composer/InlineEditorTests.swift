import AppKit
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
import FabricUI
import Testing

/// Slack's edit in place (DESIGN.md C61, `composer/047`): the message is edited by a composer of its own in its row, the
/// conversation's box stays live and keeps its draft, Return or Save Changes records one `m.replace`, an unchanged text
/// and Escape record nothing, and the editor is Slack's small box with Cancel and Save Changes under it.
@MainActor
struct InlineEditorTests {
    /// The message edited: "see you at nine".
    static func message() throws -> EditableMessage {
        EditableMessage(
            event: try EventId("$own"), document: RichDocument(blocks: [.paragraph([.text("see you at nine")])]),
            mentions: DocumentMentions(users: [], room: .absent))
    }

    /// Up in the empty box hands the newest own message to the host to edit in place; the box stays a new message.
    @Test func upInTheEmptyBoxHandsTheEditToTheHost() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let message = try Self.message()
        fixture.host.lastOwnMessage = .message(message)

        // Act
        fixture.controller.textView.doCommand(by: #selector(NSResponder.moveUp(_:)))

        // Assert
        #expect(fixture.host.editedInPlace == [message])
        #expect(fixture.controller.model.mode == .new)
        #expect(fixture.controller.textView.string.isEmpty)
    }

    /// With a draft in the box, the edit's Save Changes records exactly one `m.replace` of the message with the edited
    /// text and ends the edit; the box keeps its draft and its mode, and its saved draft is never deleted.
    @Test func saveRecordsOneReplacementAndLeavesTheDraftAlone() async throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        fixture.type("half a thought")
        let editor = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference())
        var ends = 0
        editor.onEnd = { ends += 1 }
        let view = editor.composer.textView
        view.insertText(" sharp", replacementRange: NSRange(location: view.string.utf16.count, length: 0))

        // Act
        editor.view.saveButton.performClick(nil)
        await editor.composer.sendsSettled()

        // Assert
        let sent = fixture.sender.sent
        #expect(sent.count == 1)
        let own = try EventId("$own")
        #expect(sent.first?.kind == .edit && sent.first?.target == .event(own))
        #expect(sent.first?.content["body"] == "* see you at nine sharp")
        #expect(ends == 1)
        #expect(fixture.controller.textView.string == "half a thought")
        #expect(fixture.controller.model.mode == .new)
        #expect(fixture.drafts.deletes.isEmpty)
    }

    /// Save Changes with the text as it was loaded records nothing and ends the edit, as Cancel does; Escape in the edit
    /// records nothing and ends it too.
    @Test func unchangedSaveAndEscapeRecordNothing() async throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let unchanged = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference())
        let escaped = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference())
        var ends: [String] = []
        unchanged.onEnd = { ends.append("unchanged") }
        escaped.onEnd = { ends.append("escaped") }
        escaped.composer.textView.insertText(" maybe", replacementRange: NSRange(location: 15, length: 0))

        // Act
        unchanged.view.saveButton.performClick(nil)
        escaped.composer.textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        await unchanged.composer.sendsSettled()
        await escaped.composer.sendsSettled()

        // Assert
        #expect(fixture.sender.sent.isEmpty)
        #expect(ends == ["unchanged", "escaped"])
    }

    /// Slack's box: the text 9 pt from the top over the 36 pt band of cells, Aa and Emoji at the band's trailing end;
    /// Cancel 12 pt under the box in line with the text, Save Changes 10 pt after it, both 28 pt tall; Save Changes
    /// is disabled while the text is empty.
    @Test func editorDrawsSlacksBoxAndButtons() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let editor = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference())
        let view = editor.view

        // Act
        view.frame = CGRect(x: 0, y: 0, width: 500, height: view.height(cardHeight: 700))
        view.layoutSubtreeIfNeeded()
        let filled = view.saveButton.isEnabled
        editor.composer.textView.selectAll(nil)
        editor.composer.textView.deleteBackward(nil)
        let emptied = view.saveButton.isEnabled

        // Assert
        let box = view.boxHeight(cardHeight: 700)
        #expect(abs(box - 76) < 0.001, "\(box)")
        #expect(abs(view.frame.height - 116) < 0.001, "\(view.frame.height)")
        #expect(view.edge.frame == CGRect(x: 0, y: 0, width: 500, height: 76))
        #expect(view.emojiButton.frame.maxX == 500 - 8 && view.formattingButton.frame.maxX == view.emojiButton.frame.minX - 4)
        #expect(view.cancelButton.frame.minX == ComposerLayout.textInset && view.cancelButton.frame.minY == 88 && view.cancelButton.frame.height == 28)
        #expect(view.saveButton.frame.minX == view.cancelButton.frame.maxX + 10 && view.saveButton.frame.minY == 88)
        #expect(view.cancelButton.title == "Cancel" && view.saveButton.title == "Save Changes")
        #expect(filled && !emptied)
    }
}
