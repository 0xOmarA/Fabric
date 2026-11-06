import AppKit
import Testing

/// What L26 leaves alone: off-screen windows, a pasteboard of its own, mentions.
@MainActor
struct OffscreenTests {
    /// A window that is never ordered on screen, with a pasteboard of its own.
    @Test func windowStaysOffScreen() {
        // Arrange
        let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("fabric-test"))

        // Act
        pasteboard.setString("hi", forType: .string)

        // Assert
        #expect(!window.isVisible)
        #expect(pasteboard.string(forType: .string) == "hi")
    }

    // panel.orderFront(nil); NSApp.windows; NSPasteboard.general; defer: false
    /// Doc comments name `makeKeyAndOrderFront(_:)`, `NSScreen.main` and `runModal()` too.
    static let note = "orderFront(nil) NSPasteboard.general defer: false"
    /// Names that only contain the calls.
    static func near(_ presenter: Presenter) { presenter.reorderFrontmost(); _ = presenter.generalPasteboard; _ = presenter.windowsCount }
}
