import AppKit
import Testing

@testable import FabricUI

/// Editing and keyboard ownership in hosted sheets.
@MainActor
struct FormHostingTests {
    /// Choosing again replaces a leading status badge without eating a character of the message.
    @Test func choosingAStatusEmojiKeepsTheRestOfTheEditableStatus() {
        // Arrange
        let editor = NSTextView()
        editor.isFieldEditor = true
        editor.string = "☕️ Working"
        editor.setSelectedRange(NSRange(location: "☕️ Wor".utf16.count, length: 0))

        // Act
        let edited = StatusSheet.status(editor.string, choosing: "👩🏽‍💻", in: editor)

        // Assert
        #expect(StatusSheet.status("", choosing: "🏝️") == "🏝️ ")
        #expect(StatusSheet.status(" In a meeting", choosing: "📆") == "📆 In a meeting")
        #expect(StatusSheet.status("👩🏽‍💻 In a meeting", choosing: "☕️") == "☕️ In a meeting")
        #expect(StatusSheet.status("1 hour 🛴", choosing: "🏡") == "🏡 1 hour 🛴")
        #expect(edited == "👩🏽‍💻 Working")
        #expect(editor.selectedRange() == NSRange(location: "👩🏽‍💻 Wor".utf16.count, length: 0))
    }

    /// A key reaches the visible form that owns it, and the menu can still target the window.
    @Test func hostedKeysReachTheVisibleFormThatOwnsTheirBinding() throws {
        // Arrange
        let window = ShellWindow(size: ShellWindow.minimumSize, movementLog: nil)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let bindings = ShortcutBindings()
        let first = FormSheetKeyView(frame: .zero, bindings: bindings)
        let second = FormSheetKeyView(frame: .zero, bindings: bindings)
        let content = try #require(window.contentView)
        content.addSubview(first)
        content.addSubview(second)
        let command = SearchCallFileShortcuts.restoreShortcutDefaults
        var restored = 0
        first.show([SheetShortcutAction(ComposerShortcuts.cancelPrompt, perform: {})])
        second.show([SheetShortcutAction(command) { restored += 1 }])
        let key = MenuKeyEquivalent("ṝ", [.command, .option, .control])
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: key.modifiers.mask, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: key.key, charactersIgnoringModifiers: key.key, isARepeat: false, keyCode: 0))

        // Act
        let assigned = bindings.set([key], for: command)
        let menuTarget = window.shortcutTarget(for: command.id)
        let windowTarget = window.shortcutTarget(for: WindowShortcuts.settings.id)
        let handled = window.takeHostedFormShortcut(event)
        second.isHidden = true
        let afterHide = window.takeHostedFormShortcut(event)
        let targetAfterHide = window.shortcutTarget(for: command.id)

        // Assert
        #expect(assigned == .available && handled && restored == 1)
        #expect(!afterHide)
        #expect(menuTarget === second && windowTarget === window && targetAfterHide === window)
    }
}
