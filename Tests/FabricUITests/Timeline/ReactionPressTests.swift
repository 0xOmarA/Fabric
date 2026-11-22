import AppKit
import Testing

@testable import FabricPresentation
@testable import FabricUI

/// C49 reactions activate on an enabled uninterrupted release in the same capsule, or on VoiceOver press.
@MainActor
struct ReactionPressTests {
    /// An aborted or repeated release must not send. Each complete click and a VoiceOver press send once.
    @Test func aReactingMouseMustBeReleasedInsideItsCapsule() throws {
        // Arrange
        _ = NSApplication.shared
        let strip = ReactionPillsView()
        strip.onHoverCard = { _, _ in }
        strip.show([ReactionItem(key: "🎉", count: 1, own: .none)], gating: ReactionGating(adding: .allowed, takingBack: .allowed), hovering: false)
        var toggles: [String] = []
        strip.onToggle = { toggles.append($0) }
        let pill = try #require(strip.pills.first)
        pill.frame = CGRect(x: 0, y: 0, width: 60, height: 24)
        let down = try Self.event(.leftMouseDown, in: pill, point: CGPoint(x: 12, y: 12))
        let drag = try Self.event(.leftMouseDragged, in: pill, point: CGPoint(x: 70, y: 12))
        let returnInside = try Self.event(.leftMouseDragged, in: pill, point: CGPoint(x: 12, y: 12))
        let outside = try Self.event(.leftMouseUp, in: pill, point: CGPoint(x: 70, y: 12))
        let inside = try Self.event(.leftMouseUp, in: pill, point: CGPoint(x: 12, y: 12))

        // Act
        pill.mouseDown(with: down)
        let atDown = toggles
        pill.mouseDragged(with: drag)
        pill.mouseUp(with: outside)
        let atCancel = toggles
        pill.mouseDown(with: down)
        pill.mouseDragged(with: drag)
        pill.mouseDragged(with: returnInside)
        pill.mouseUp(with: inside)
        let afterReturning = toggles
        pill.mouseDown(with: down)
        pill.mouseUp(with: inside)
        pill.mouseUp(with: inside)
        let atClick = toggles
        let voiceOver = pill.accessibilityPerformPress()

        // Assert
        #expect(atDown.isEmpty && atCancel.isEmpty && afterReturning.isEmpty)
        #expect(atClick == ["🎉"])
        #expect(voiceOver && toggles == ["🎉", "🎉"])
    }

    /// Constructs a local event without posting it or moving the pointer.
    private static func event(_ kind: NSEvent.EventType, in view: NSView, point: CGPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: kind, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
}
