import AppKit
import FabricPlatform
import Testing

/// The in-app driver's `first-click` reads what a click at a point meets as AppKit decides it in a window that is not
/// key: the view the window's own hit test finds, and whether that view takes the first click. A row of the acceptance
/// runner names from it the view that swallowed a click (2026-11-13: a sidebar row's label took a real click and
/// dropped it, and the row could only say the conversation did not open). AppKit's own label answers true, so the
/// view that declines here is a plain view, as most of the app's custom views are.
@MainActor
struct SuiteDriverFirstClickTests {
    /// A view that takes the first click.
    final class Taker: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    /// A view that keeps NSView's answer: it does not take the first click.
    final class Plain: NSView {}

    /// A window that is never shown, holding a plain view and, beside it, a view that takes the first click.
    func window() -> (NSWindow, Plain, Taker) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        let plain = Plain(frame: NSRect(x: 10, y: 10, width: 120, height: 20))
        let taker = Taker(frame: NSRect(x: 150, y: 10, width: 120, height: 20))
        content.addSubview(plain)
        content.addSubview(taker)
        window.contentView = content
        return (window, plain, taker)
    }

    /// A click on the plain view meets it; it does not take the first click, so the mouse-down is not delivered in a
    /// window that is not key; the chain runs up to the content view.
    @Test func aClickOnAViewThatDeclinesTheFirstClickIsNotDelivered() throws {
        // Arrange
        let (window, _, _) = window()

        // Act
        let lines = SuiteDriverCommands.firstClick(at: NSPoint(x: 20, y: 20), in: window, appActive: false)

        // Assert
        let summary = try #require(lines.first)
        #expect(summary["hit"] as? String == "Plain")
        #expect(summary["takesFirstClick"] as? Bool == false)
        #expect(summary["delivered"] as? Bool == false)
        #expect(lines.dropFirst().map { $0["class"] as? String } == ["Plain", "NSView"])
    }

    /// A content view that draws from the top (flipped), as the app's is: the point is found where it is in the window,
    /// not at the mirrored height (2026-11-13: a click on Save was read as landing on a message's text far below it).
    /// Window coordinates run from the bottom, so y 80 of the 100 pt window is 20 pt from the top, inside the top view.
    @Test func aFlippedContentViewIsHitWhereThePointIs() throws {
        // Arrange
        final class Flipped: NSView {
            override var isFlipped: Bool { true }
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = Flipped(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        let top = Taker(frame: NSRect(x: 10, y: 10, width: 120, height: 20))
        let bottom = Plain(frame: NSRect(x: 10, y: 70, width: 120, height: 20))
        content.addSubview(top)
        content.addSubview(bottom)
        window.contentView = content

        // Act
        let lines = SuiteDriverCommands.firstClick(at: NSPoint(x: 20, y: 80), in: window, appActive: false)

        // Assert
        let summary = try #require(lines.first)
        #expect(summary["hit"] as? String == "Taker")
        #expect(summary["delivered"] as? Bool == true)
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
