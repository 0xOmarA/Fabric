import AppKit
import FabricPlatform
import Testing

@MainActor
@Suite(.serialized)
struct SuitePointerTests {
    /// Like a message's controls, the view replaces its area when asked to update tracking.
    private final class Target: NSView {
        private var area: NSTrackingArea?
        var events: [String] = []

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let tracking = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .mouseMoved, .activeAlways], owner: self)
            addTrackingArea(tracking)
            area = tracking
        }

        override func mouseEntered(with event: NSEvent) { events.append("enter") }
        override func mouseExited(with event: NSEvent) { events.append("exit") }
        override func mouseMoved(with event: NSEvent) { events.append("move") }
    }

    @Test func movingInsideOneTargetDoesNotVisitItsSiblingsOrReenterIt() {
        // Arrange
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 260), styleMask: .titled, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer {
            _ = SuitePointer.leave()
            window.close()
        }
        let first = Target(frame: CGRect(x: 80, y: 40, width: 64, height: 40))
        let other = Target(frame: CGRect(x: 180, y: 40, width: 64, height: 40))
        for target in [first, other] {
            target.clipsToBounds = false
            window.contentView?.addSubview(target)
        }

        // Act
        for x in [100, 107, 119, 160] {
            _ = SuitePointer.hover(at: CGPoint(x: x, y: 50), in: window)
        }

        // Assert
        #expect(first.events == ["enter", "move", "move", "move", "exit"])
        #expect(other.events.isEmpty)
    }
}
