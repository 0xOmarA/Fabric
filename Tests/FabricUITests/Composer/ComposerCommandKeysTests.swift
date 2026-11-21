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

    /// Apply Markdown formats plain runs in a draft that already contains toolbar formatting.
    @Test func markdownKeepsExistingRichRuns() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.view.shortcutSettings = .off
        keyboard.view.applyFormat(.italic, sender: nil)
        keyboard.type("keep")
        keyboard.view.applyFormat(.italic, sender: nil)
        keyboard.type(" **strong**")

        // Act
        _ = keyboard.shortcut("f", keyCode: 3, [.command, .shift])

        // Assert
        #expect(keyboard.document == RichDocument(blocks: [.paragraph([
            .styled(.italic, [.text("keep")]), .text(" "), .styled(.bold, [.text("strong")]),
        ])]))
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

    /// The command, built menu, and shortcut panel follow a changed or cleared format assignment.
    @Test func customBoldKeyFollowsTheMenuAndPanel() {
        // Arrange
        let bindings = ShortcutBindings()
        let keyboard = ComposerKeyboard(bindings: bindings)
        defer { keyboard.close() }
        let menu = MainMenuBuilder.build(bindings: bindings)
        let command = ComposerShortcuts.command(for: .bold)
        let custom = MenuKeyEquivalent("b", [.control, .option, .command])

        // Act
        let assignment = bindings.set([custom], for: command)
        let row = ShortcutCatalog.panelRows(bindings: bindings).first { $0.id == "slack.66" }
        let item = menu.menu(.format)?.items.first { ($0.representedObject as? String) == command.id }
        let assignedMenuKey = item.flatMap(MenuKeyEquivalent.init(of:))
        let tookOldKey = keyboard.shortcut("b", keyCode: 11, [.command])
        let tookNewKey = keyboard.shortcut("b", keyCode: 11, custom.modifiers.mask)
        let bold = keyboard.view.formatsCoveringSelection().contains(.bold)
        _ = bindings.set([], for: command)
        let tookClearedKey = keyboard.shortcut("b", keyCode: 11, custom.modifiers.mask)
        bindings.restoreDefaults()
        let tookResetKey = keyboard.shortcut("b", keyCode: 11, [.command])

        // Assert
        #expect(assignment == .available)
        #expect(row?.keys == custom.display)
        #expect(assignedMenuKey == custom)
        #expect(!tookOldKey)
        #expect(tookNewKey && bold)
        #expect(!tookClearedKey)
        #expect(tookResetKey && !keyboard.view.formatsCoveringSelection().contains(.bold))
    }

    /// Rebinding send leaves native Return as a newline and sends on the assigned chord.
    @Test func rebindingReturnLeavesItAsTextEditing() {
        // Arrange
        let bindings = ShortcutBindings()
        let keyboard = ComposerKeyboard(bindings: bindings)
        defer { keyboard.close() }
        keyboard.type("draft")
        let key = MenuKeyEquivalent("d", [.control, .option, .command])

        // Act
        let assignment = bindings.set([key], for: ComposerShortcuts.send)
        keyboard.press(.returnKey)
        let sentByReturn = keyboard.actions.sends
        let handled = keyboard.shortcut("d", keyCode: 2, key.modifiers.mask)

        // Assert
        #expect(assignment == .available)
        #expect(sentByReturn.isEmpty)
        #expect(handled)
        #expect(keyboard.actions.sends == ["draft\n"])
    }

    /// Composer assignments leave typing and native editing strokes to AppKit.
    @Test func bindingRejectsTypingAndNativeEditingKeys() {
        // Arrange
        let bindings = ShortcutBindings()
        let command = ComposerShortcuts.applyMarkdown

        // Act
        let bareKey = bindings.check([MenuKeyEquivalent("n", [])], for: command)
        let accentedLetter = bindings.check([MenuKeyEquivalent("e", [.option])], for: command)
        let extendSelection = bindings.check([MenuKeyEquivalent(MenuKeyEquivalent.upArrow, [.shift])], for: command)

        // Assert
        #expect(bareKey == .modifierRequired)
        #expect(accentedLetter == .reserved)
        #expect(extendSelection == .reserved)
    }

    /// A rejected single-letter binding leaves that letter available for ordinary typing.
    @Test func bareLetterTypesInsteadOfRunningACommand() {
        // Arrange
        let bindings = ShortcutBindings()
        let keyboard = ComposerKeyboard(bindings: bindings)
        defer { keyboard.close() }
        let command = ComposerShortcuts.command(for: .bold)

        // Act
        let assignment = bindings.set([MenuKeyEquivalent("b", [])], for: command)
        keyboard.type("b")

        // Assert
        #expect(assignment == .modifierRequired)
        #expect(keyboard.document == RichDocument(blocks: [.paragraph([.text("b")])]))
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
