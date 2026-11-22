import AppKit
import FabricComponents
import Testing

/// Poll Details takes the keyboard as it opens, so one Escape closes it (B-103).
@MainActor
struct PopoverListKeyboardTests {
    /// Escape pressed in the list becomes the system's cancel command and reaches the popover's owner.
    @Test func escapeInTheListReachesItsOwner() throws {
        // Arrange
        _ = NSApplication.shared
        let font = NSFont.systemFont(ofSize: 13)
        let look = AppKitPopoverListView.Look(fonts: (font, font, font, font), body: .labelColor, metadata: .secondaryLabelColor)
        let list = AppKitPopoverListView(title: "Poll Details", groups: [], look: look)
        let owner = CancelCounter(frame: list.frame)
        owner.addSubview(list)
        let window = NSWindow(contentRect: list.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = owner
        defer { window.close() }
        let escape = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))

        // Act
        let tookKeyboard = window.makeFirstResponder(list)
        list.keyDown(with: escape)

        // Assert
        #expect(tookKeyboard)
        #expect(owner.cancels == 1)
    }

    /// Stands in for the popover's controller, next in the list's responder chain, and counts its cancel commands.
    private final class CancelCounter: NSView {
        /// The cancel commands received.
        var cancels = 0

        /// Counts Escape's command.
        override func cancelOperation(_ sender: Any?) {
            cancels += 1
        }
    }
}
