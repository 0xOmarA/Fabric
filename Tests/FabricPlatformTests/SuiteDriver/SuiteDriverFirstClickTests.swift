import AppKit
import FabricPlatform
import Testing

/// The in-app driver's `first-click` reads what a click at a point meets as AppKit decides it in a window that is not
/// key: the view the window's own hit test finds, and whether that view takes the first click. A row of the acceptance
/// runner names from it the view that swallowed a click (2026-11-13: a sidebar row's label took a real click and
/// dropped it, and the row could only say the conversation did not open).
@MainActor
struct SuiteDriverFirstClickTests {
    /// A view that takes the first click.
    final class Taker: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    /// A window that is never shown, holding a label and, beside it, a view that takes the first click.
    func window() -> (NSWindow, NSTextField, Taker) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        let label = NSTextField(labelWithString: "Basic Path Two")
        label.frame = NSRect(x: 10, y: 10, width: 120, height: 20)
        let taker = Taker(frame: NSRect(x: 150, y: 10, width: 120, height: 20))
        content.addSubview(label)
        content.addSubview(taker)
        window.contentView = content
        return (window, label, taker)
    }

    /// A click on the label meets the label, which does not take the first click, so the mouse-down is not delivered in
    /// a window that is not key; the chain stops at the label, a control.
    @Test func aClickOnALabelIsNotDeliveredInAWindowThatIsNotKey() throws {
        // Arrange
        let (window, _, _) = window()

        // Act
        let lines = SuiteDriverCommands.firstClick(at: NSPoint(x: 20, y: 20), in: window, appActive: false)

        // Assert
        let summary = try #require(lines.first)
        #expect(summary["hit"] as? String == "NSTextField")
        #expect(summary["takesFirstClick"] as? Bool == false)
        #expect(summary["delivered"] as? Bool == false)
        #expect(lines.dropFirst().map { $0["class"] as? String } == ["NSTextField"])
    }

    /// A click on a view that takes the first click is delivered; its chain runs up to the content view.
    @Test func aClickOnAViewThatTakesTheFirstClickIsDelivered() throws {
        // Arrange
        let (window, _, _) = window()

        // Act
        let lines = SuiteDriverCommands.firstClick(at: NSPoint(x: 160, y: 20), in: window, appActive: false)

        // Assert
        let summary = try #require(lines.first)
        #expect(summary["hit"] as? String == "Taker")
        #expect(summary["takesFirstClick"] as? Bool == true)
        #expect(summary["delivered"] as? Bool == true)
        #expect(lines.dropFirst().map { $0["acceptsFirstMouse"] as? Bool } == [true, false])
    }
}
