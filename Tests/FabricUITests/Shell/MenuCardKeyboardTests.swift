import AppKit
import Testing

@testable import FabricUI

/// A menu card takes the keyboard as Slack's menus do: it is the window's first responder while it shows and gives the
/// keyboard back when it closes, and Escape handed to the window closes it wherever the window's keyboard is.
@MainActor
@Suite(.serialized)
struct MenuCardKeyboardTests {
    /// A window whose content holds a text field, which has the keyboard, and a plain view to open cards from.
    static func scene() -> (window: ShellWindow, field: NSTextField, anchor: NSView) {
        let window = ShellWindow(size: NSSize(width: 900, height: 600))
        window.isReleasedWhenClosed = false
        let content = NSView(frame: CGRect(x: 0, y: 0, width: 900, height: 600))
        window.contentView = content
        let field = NSTextField(frame: CGRect(x: 20, y: 20, width: 200, height: 22))
        content.addSubview(field)
        let anchor = NSView(frame: CGRect(x: 300, y: 400, width: 28, height: 28))
        content.addSubview(anchor)
        window.makeFirstResponder(field)
        return (window, field, anchor)
    }

    /// A menu of two items.
    static func menu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        ["Photos…", "Stickers"].forEach { menu.addItem(NSMenuItem(title: $0, action: Selector(("chooseSample:")), keyEquivalent: "")) }
        return menu
    }

    /// A key-down of `code` with `characters` for `window`.
    static func key(_ code: UInt16, _ characters: String, in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    /// The open card is the first responder and ↓ sent to the window highlights its first item; Escape closes it and the
    /// field has the keyboard again.
    @Test func anOpenCardTakesTheKeyboardAndGivesItBackOnEscape() throws {
        // Arrange
        let (window, field, anchor) = Self.scene()

        // Act
        let card = try #require(MenuCard.show(Self.menu(), from: anchor))
        let tookKeyboard = window.firstResponder === card.view
        window.sendEvent(try Self.key(125, "\u{F701}", in: window))
        let highlighted = card.view.highlighted
        window.sendEvent(try Self.key(53, "\u{1B}", in: window))
        let shown = card.isShown
        let back = window.firstResponder === field.currentEditor() || window.firstResponder === field
        window.close()

        // Assert
        #expect(tookKeyboard)
        #expect(highlighted == 0)
        #expect(!shown && back)
    }

    /// An open card cannot keep receiving input outside the resized window or reappear on expanding it.
    @Test func resizingDismissesTheCardAndReturnsFocus() throws {
        let (window, field, anchor) = Self.scene()
        defer { window.close() }
        let card = try #require(MenuCard.show(Self.menu(), from: anchor))
        #expect(window.firstResponder === card.view)
        window.setContentSize(NSSize(width: 480, height: 480))
        #expect(!card.isShown)
        #expect(window.firstResponder === field.currentEditor() || window.firstResponder === field)
        window.setContentSize(NSSize(width: 900, height: 600))
        #expect(MenuCard.showing(in: window) == nil)
        let detached = unsafe card.view.superview == nil
        #expect(detached)
    }

    /// With the keyboard moved elsewhere in the window while the card shows, Escape handed to the window still closes it,
    /// and the keyboard stays where it went.
    @Test func escapeClosesTheCardWhereverTheWindowsKeyboardIs() throws {
        // Arrange
        let (window, field, anchor) = Self.scene()
        let card = try #require(MenuCard.show(Self.menu(), from: anchor))

        // Act
        window.makeFirstResponder(field)
        window.sendEvent(try Self.key(53, "\u{1B}", in: window))
        let shown = card.isShown
        let stayed = window.firstResponder === field.currentEditor() || window.firstResponder === field
        window.close()

        // Assert
        #expect(!shown && stayed)
    }
}
