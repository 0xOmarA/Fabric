import AppKit
import FabricUI
import Testing

/// The DMs Unread switch takes the library's press: held on pointer-down, flipped on release inside (B-129).
@MainActor
@Suite
struct UnreadSwitchPressTests {
    /// Pointer-down holds the switch without flipping it; the release inside flips it once; a press dragged out and
    /// released leaves it as it was.
    @Test func theSwitchFlipsOnReleaseInsideOnly() throws {
        // Arrange
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 80), styleMask: [.borderless], backing: .buffered, defer: true)
        let toggle = ListSwitch()
        toggle.frame.origin = NSPoint(x: 20, y: 20)
        window.contentView?.addSubview(toggle)
        let middle = NSPoint(x: toggle.frame.midX, y: toggle.frame.midY)
        let event = { (type: NSEvent.EventType, point: NSPoint) throws -> NSEvent in
            try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
        }

        // Act
        toggle.mouseDown(with: try event(.leftMouseDown, middle))
        let held = (toggle.isPressed, toggle.state)
        toggle.mouseUp(with: try event(.leftMouseUp, middle))
        let released = (toggle.isPressed, toggle.state)
        toggle.mouseDown(with: try event(.leftMouseDown, middle))
        toggle.mouseDragged(with: try event(.leftMouseDragged, NSPoint(x: 150, y: 60)))
        toggle.mouseUp(with: try event(.leftMouseUp, middle))
        let cancelled = toggle.state

        // Assert
        #expect(held == (true, .off))
        #expect(released == (false, .on))
        #expect(cancelled == .on)
    }
}
