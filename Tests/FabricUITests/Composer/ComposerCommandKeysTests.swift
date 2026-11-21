import AppKit
import FabricRichText
import FabricUI
import Testing

/// Composer shortcuts delivered through the window's key equivalent path.
@MainActor
@Suite
struct ComposerCommandKeysTests {
    /// Apply Markdown interprets draft text and can be undone in one edit.
    @Test func markdownShortcutFormatsTheDraftAndUndoRestoresIt() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.view.shortcutSettings = .off
        keyboard.type("say **hello**")

        // Act
        let handled = keyboard.shortcut("f", keyCode: 3, [.command, .shift])
        let formatted = keyboard.document
        keyboard.undo.undo()

        // Assert
        #expect(handled)
        #expect(formatted == RichDocument(blocks: [.paragraph([.text("say "), .styled(.bold, [.text("hello")])])]))
        #expect(keyboard.view.string == "say **hello**")
    }

    /// Apply Markdown cannot run while another AppKit control owns the keyboard.
    @Test func markdownShortcutLeavesAnUnfocusedComposerAlone() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.view.shortcutSettings = .off
        keyboard.type("**hello**")
        let other = NSTextView(frame: .zero)
        keyboard.window.contentView?.addSubview(other)
        keyboard.window.makeFirstResponder(other)

        // Act
        let handled = keyboard.shortcut("f", keyCode: 3, [.command, .shift])

        // Assert
        #expect(!handled)
        #expect(keyboard.window.firstResponder === other)
        #expect(keyboard.view.string == "**hello**")
    }

    /// A read-only composer cannot run the Markdown shortcut.
    @Test func markdownShortcutRespectsAReadOnlyComposer() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.view.shortcutSettings = .off
        keyboard.type("**hello**")
        keyboard.view.isEditable = false

        // Act
        _ = keyboard.shortcut("f", keyCode: 3, [.command, .shift])

        // Assert
        #expect(keyboard.view.string == "**hello**")
    }

    /// The unimplemented Slack snippet chord must never send a draft.
    @Test func snippetShortcutDoesNotSend() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("still a draft")

        // Act
        keyboard.press(.returnKey, [.command, .shift])

        // Assert
        #expect(keyboard.actions.sends.isEmpty)
        #expect(keyboard.view.string == "still a draft")
    }

    /// Composer formatting leaves marked text and typing attributes to the input method.
    @Test func formatShortcutRespectsMarkedText() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.view.setMarkedText("日本", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))

        // Act
        _ = keyboard.shortcut("b", keyCode: 11, [.command])

        // Assert
        #expect(keyboard.view.hasMarkedText())
        #expect(keyboard.view.string == "日本")
        #expect(!keyboard.view.formatsCoveringSelection().contains(.bold))
    }
}
