import AppKit
import FabricComponents
import Testing

/// The sidebar list draws its keyboard ring only for focus a key brought, never after a click (C33).
@MainActor
struct SidebarKeyboardRingTests {
    /// Focus given without a pointer press shows the ring; a pointer press hides it while the list keeps focus; the next
    /// key the list takes shows it again; focus leaving hides it.
    @Test func aClickFocusesTheListWithoutItsRing() throws {
        // Arrange
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
        let table = SidebarListTable(identifier: "conversations")
        table.frame = NSRect(x: 0, y: 0, width: 260, height: 200)
        table.onArrowKey = { _ in true }
        window.contentView?.addSubview(table)
        let down = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: String(UnicodeScalar(NSDownArrowFunctionKey)!),
            charactersIgnoringModifiers: String(UnicodeScalar(NSDownArrowFunctionKey)!), isARepeat: false, keyCode: 125))

        // Act
        let focused = window.makeFirstResponder(table)
        let byKeyboard = table.showsKeyboardRing
        table.notePointerPress()
        let afterClick = (table.hasKeyboardFocus, table.showsKeyboardRing)
        table.keyDown(with: down)
        let afterKey = table.showsKeyboardRing
        _ = window.makeFirstResponder(nil)
        let afterLeaving = table.showsKeyboardRing

        // Assert
        #expect(focused && byKeyboard)
        #expect(afterClick == (true, false))
        #expect(afterKey && !afterLeaving)
    }
}
