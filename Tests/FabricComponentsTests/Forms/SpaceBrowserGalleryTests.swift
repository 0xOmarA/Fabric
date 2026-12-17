import AppKit
import FabricComponents
import Testing

@MainActor
struct SpaceBrowserGalleryTests {
    /// A click paints the held state and acts on release inside; crossing the edge cancels even after re-entry.
    @Test(arguments: [false, true])
    func disclosureWaitsForReleaseAndCancelsADragOutside(dragOut: Bool) throws {
        let ink = NSColor(srgbRed: 0.24, green: 0.42, blue: 0.62, alpha: 1)
        let label = NSTextField(labelWithString: "⌄  Design")
        label.translatesAutoresizingMaskIntoConstraints = false
        let group = SpaceGroupDisclosure(
            title: "Design", row: label, collapsed: false,
            focusRing: NSView(), hoverInk: { _ in .clear }, pressedInk: { _ in ink })
        group.frame = CGRect(x: 0, y: 0, width: 220, height: 28)
        var toggles = 0
        group.onClick = { toggles += 1 }
        let inside = CGPoint(x: 20, y: 14)
        let outside = CGPoint(x: 240, y: 14)
        let down = try Self.pointer(.leftMouseDown, at: inside)
        let leave = try Self.pointer(.leftMouseDragged, at: outside)
        let reenter = try Self.pointer(.leftMouseDragged, at: inside)
        let up = try Self.pointer(.leftMouseUp, at: inside)

        group.mouseDown(with: down)
        let onDown = toggles
        let held = group.layer?.backgroundColor
        if dragOut {
            group.mouseDragged(with: leave)
            group.mouseDragged(with: reenter)
        }
        group.mouseUp(with: up)

        #expect(onDown == 0)
        #expect(held == ink.cgColor)
        #expect(group.layer?.backgroundColor == nil)
        #expect(toggles == (dragOut ? 0 : 1))
    }

    /// A local test event that never enters the system event stream.
    private static func pointer(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
    }
}
