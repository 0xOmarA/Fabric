import AppKit
import FabricRichText
import FabricStrings
import FabricUI
import Testing

/// Composer shortcuts delivered through the window's key equivalent path.
@MainActor
@Suite
struct ComposerCommandKeysTests {
    /// Apply Markdown interprets draft text and can be undone in one edit.
    @Test func markdownShortcutFormatsTheDraftAndUndoRestoresIt() {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.view.shortcutSettings = .off
        keyboard.type("## Heading\nsay **hello**")

        let handled = keyboard.shortcut("f", keyCode: 3, [.command, .shift])
        let formatted = keyboard.document
        keyboard.undo.undo()

        #expect(handled)
        #expect(formatted == RichDocument(blocks: [
            .heading(.two, [.text("Heading")]), .paragraph([.text("say "), .styled(.bold, [.text("hello")])]),
        ]))
        #expect(keyboard.view.string == "## Heading\nsay **hello**")
    }

    /// Apply Markdown formats plain runs in a draft that already contains toolbar formatting.
    @Test func markdownKeepsExistingRichRuns() {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.view.shortcutSettings = .off
        keyboard.view.applyFormat(.italic, sender: nil)
        keyboard.type("keep")
        keyboard.view.applyFormat(.italic, sender: nil)
        keyboard.type(" **strong**")

        _ = keyboard.shortcut("f", keyCode: 3, [.command, .shift])

        #expect(keyboard.document == RichDocument(blocks: [.paragraph([
            .styled(.italic, [.text("keep")]), .text(" "), .styled(.bold, [.text("strong")]),
        ])]))
    }

    /// Apply Markdown cannot run while another AppKit control owns the keyboard.
    @Test func markdownShortcutLeavesAnUnfocusedComposerAlone() {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.view.shortcutSettings = .off
        keyboard.type("**hello**")
        let other = NSTextView(frame: .zero)
        keyboard.window.contentView?.addSubview(other)
        keyboard.window.makeFirstResponder(other)

        let handled = keyboard.shortcut("f", keyCode: 3, [.command, .shift])

        #expect(!handled)
        #expect(keyboard.window.firstResponder === other)
        #expect(keyboard.view.string == "**hello**")
    }

    /// A read-only composer cannot run the Markdown shortcut.
    @Test func markdownShortcutRespectsAReadOnlyComposer() {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.view.shortcutSettings = .off
        keyboard.type("**hello**")
        keyboard.view.isEditable = false

        _ = keyboard.shortcut("f", keyCode: 3, [.command, .shift])

        #expect(keyboard.view.string == "**hello**")
    }

    /// The command, built menu, and shortcut panel follow a changed or cleared format assignment.
    @Test func customBoldKeyFollowsTheMenuAndPanel() {
        let bindings = ShortcutBindings()
        let keyboard = ComposerKeyboard(bindings: bindings)
        defer { keyboard.close() }
        let menu = MainMenuBuilder.build(bindings: bindings)
        let command = ComposerShortcuts.command(for: .bold)
        let custom = MenuKeyEquivalent("b", [.control, .option, .command])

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

        #expect(assignment == .available)
        #expect(row?.keys == custom.display)
        #expect(assignedMenuKey == custom)
        #expect(!tookOldKey)
        #expect(tookNewKey && bold)
        #expect(!tookClearedKey)
        #expect(tookResetKey && !keyboard.view.formatsCoveringSelection().contains(.bold))
    }

    /// The open format palette reads the same current assignment as the main menu.
    @Test func formatPaletteUpdatesItsTooltipWhenKeysChange() throws {
        let bindings = ShortcutBindings()
        let keyboard = ComposerKeyboard(bindings: bindings)
        defer { keyboard.close() }
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: keyboard.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
        let selector = #selector(ComposerTextView.toggleComposerBold(_:))
        let palette = try #require(keyboard.view.menu(for: event)?.items.first {
            $0.identifier == ComposerTextView.formatPaletteIdentifier
        }?.submenu)
        let bold = try #require(palette.items.first { $0.action == selector })
        let command = ComposerShortcuts.command(for: .bold)
        let custom = MenuKeyEquivalent("b", [.control, .option, .command])

        let assignment = bindings.set([custom], for: command)
        let newHint = bold.toolTip
        _ = bindings.set([], for: command)

        #expect(assignment == .available)
        #expect(newHint == "\(bold.title) \(custom.display)")
        #expect(bold.toolTip == bold.title)
    }

    /// Rebinding send leaves native Return as a newline and sends on the assigned chord.
    @Test func rebindingReturnLeavesItAsTextEditing() {
        let bindings = ShortcutBindings()
        let keyboard = ComposerKeyboard(bindings: bindings)
        defer { keyboard.close() }
        keyboard.type("draft")
        let key = MenuKeyEquivalent("d", [.control, .option, .command])

        let assignment = bindings.set([key], for: ComposerShortcuts.send)
        keyboard.press(.returnKey)
        let sentByReturn = keyboard.actions.sends
        let handled = keyboard.shortcut("d", keyCode: 2, key.modifiers.mask)

        #expect(assignment == .available)
        #expect(sentByReturn.isEmpty)
        #expect(handled)
        #expect(keyboard.actions.sends == ["draft\n"])
    }

    @Test func removingTheSendBindingKeepsReturnsQuoteEditing() {
        let bindings = ShortcutBindings()
        _ = bindings.set([], for: ComposerShortcuts.send)
        let keyboard = ComposerKeyboard(bindings: bindings)
        defer { keyboard.close() }
        keyboard.type(">Hello World")

        keyboard.press(.returnKey)
        keyboard.press(.returnKey)
        keyboard.type("Outside the quote")

        #expect(keyboard.actions.sends.isEmpty)
        #expect(keyboard.sent.html == "<blockquote>Hello World</blockquote><p>Outside the quote</p>")
    }

    /// Assigned keys invoke the names in Settings even when native Return inserts a line.
    @Test func assignedSendAndNewLineKeepTheirActionsWithAnAlternateReturnSetting() {
        let bindings = ShortcutBindings()
        let keyboard = ComposerKeyboard(returnSetting: .returnInsertsNewline, bindings: bindings)
        defer { keyboard.close() }
        let sendKey = MenuKeyEquivalent("d", [.control, .option, .command])
        let newLineKey = MenuKeyEquivalent("l", [.control, .option, .command])
        keyboard.type("draft")

        let sendAssignment = bindings.set([sendKey], for: ComposerShortcuts.send)
        let newLineAssignment = bindings.set([newLineKey], for: ComposerShortcuts.newLine)
        let tookNewLine = keyboard.shortcut("l", keyCode: 37, newLineKey.modifiers.mask)
        let sentBeforeSend = keyboard.actions.sends
        let tookSend = keyboard.shortcut("d", keyCode: 2, sendKey.modifiers.mask)

        #expect(sendAssignment == .available && newLineAssignment == .available)
        #expect(tookNewLine && sentBeforeSend.isEmpty)
        #expect(tookSend && keyboard.actions.sends == ["draft\n"])
    }

    /// Send with Command-Return follows a user's assignment and recovers its original chord on reset.
    @Test func assignedCommandReturnSendsThroughTheComposer() {
        let bindings = ShortcutBindings()
        let keyboard = ComposerKeyboard(returnSetting: .returnInsertsNewline, bindings: bindings)
        defer { keyboard.close() }
        keyboard.type("draft")
        let key = MenuKeyEquivalent("d", [.control, .option, .command])

        let assigned = bindings.set([key], for: ComposerShortcuts.sendWithCommand)
        _ = keyboard.shortcut("\r", keyCode: 36, [.command])
        let sentByOldKey = keyboard.actions.sends
        let tookAssigned = keyboard.shortcut("d", keyCode: 2, key.modifiers.mask)
        let cleared = bindings.set([], for: ComposerShortcuts.sendWithCommand)
        let tookCleared = keyboard.shortcut("d", keyCode: 2, key.modifiers.mask)
        bindings.restoreDefaults()
        let tookDefault = keyboard.shortcut("\r", keyCode: 36, [.command])

        #expect(assigned == .available && cleared == .available)
        #expect(sentByOldKey.isEmpty && tookAssigned && !tookCleared && tookDefault)
        #expect(keyboard.actions.sends == ["draft", "draft"])
    }

    /// Composer assignments leave typing and native editing strokes to AppKit.
    @Test func bindingRejectsTypingAndNativeEditingKeys() {
        let bindings = ShortcutBindings()
        let command = ComposerShortcuts.applyMarkdown

        let bareKey = bindings.check([MenuKeyEquivalent("n", [])], for: command)
        let accentedLetter = bindings.check([MenuKeyEquivalent("e", [.option])], for: command)
        let extendSelection = bindings.check([MenuKeyEquivalent(MenuKeyEquivalent.upArrow, [.shift])], for: command)

        #expect(bareKey == .modifierRequired)
        #expect(accentedLetter == .reserved)
        #expect(extendSelection == .reserved)
    }

    /// Settings rejects shortcuts AppKit uses for deletion, cursor movement, and key-view navigation.
    @Test(arguments: [
        MenuKeyEquivalent("\u{7f}", [.option]),
        MenuKeyEquivalent("\u{7f}", [.command]),
        MenuKeyEquivalent("\u{f728}", [.option]),
        MenuKeyEquivalent(MenuKeyEquivalent.upArrow, [.control]),
        MenuKeyEquivalent(MenuKeyEquivalent.pageUp, [.shift]),
        MenuKeyEquivalent("\r", [.control]),
        MenuKeyEquivalent("\t", [.control, .shift]),
        MenuKeyEquivalent("a", [.control, .shift]),
        MenuKeyEquivalent(" ", [.control]),
        MenuKeyEquivalent(" ", [.control, .option]),
    ])
    func nativeEditingKeysAreReservedInTheComposerAndItsSheets(_ key: MenuKeyEquivalent) {
        let bindings = ShortcutBindings()

        let composer = bindings.check([key], for: ComposerShortcuts.applyMarkdown)
        let sheet = bindings.check([key], for: ComposerShortcuts.applyLink)

        #expect(composer == .reserved)
        #expect(sheet == .reserved)
    }

    /// The unavailable Slack snippet chord stays free even outside the composer.
    @Test func snippetShortcutCannotBeAssignedInAnotherScope() {
        let sheet = ComposerShortcuts.applyLink
        let message = ShortcutCommand("test.message", title: .menuTapback, keys: [], scope: .message)
        let bindings = ShortcutBindings(commands: [sheet, message])
        let key = ComposerShortcuts.unsupportedSnippetKey

        let sheetResult = bindings.set([key], for: sheet)
        let messageResult = bindings.set([key], for: message)

        #expect(sheetResult == .reserved)
        #expect(messageResult == .reserved)
        #expect(bindings.keys(for: sheet).isEmpty && bindings.keys(for: message).isEmpty)
    }

    /// A rejected single-letter binding leaves that letter available for ordinary typing.
    @Test func bareLetterTypesInsteadOfRunningACommand() {
        let bindings = ShortcutBindings()
        let keyboard = ComposerKeyboard(bindings: bindings)
        defer { keyboard.close() }
        let command = ComposerShortcuts.command(for: .bold)

        let assignment = bindings.set([MenuKeyEquivalent("b", [])], for: command)
        keyboard.type("b")

        #expect(assignment == .modifierRequired)
        #expect(keyboard.document == RichDocument(blocks: [.paragraph([.text("b")])]))
    }

    /// The unimplemented Slack snippet chord must never send a draft.
    @Test func snippetShortcutDoesNotSend() {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("still a draft")

        keyboard.press(.returnKey, [.command, .shift])

        #expect(keyboard.actions.sends.isEmpty)
        #expect(keyboard.view.string == "still a draft")
    }

    /// Composer formatting leaves marked text and typing attributes to the input method.
    @Test func formatShortcutRespectsMarkedText() {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.view.setMarkedText("日本", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))

        _ = keyboard.shortcut("b", keyCode: 11, [.command])

        #expect(keyboard.view.hasMarkedText())
        #expect(keyboard.view.string == "日本")
        #expect(!keyboard.view.formatsCoveringSelection().contains(.bold))
    }
}
