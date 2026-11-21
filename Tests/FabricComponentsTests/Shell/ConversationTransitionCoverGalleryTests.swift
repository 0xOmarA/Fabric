import AppKit
import FabricComponents
import Testing

/// The outbound picture takes the place of an incoming target until its conversation is ready.
@MainActor
struct ConversationTransitionCoverGalleryTests {
    /// A click and keyboard focus stop at the cover while the hidden controls are absent from accessibility.
    @Test func theCoverOwnsInteractionWhileItShows() throws {
        // Arrange
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.borderless], backing: .buffered, defer: true)
        let pane = NSView(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        let target = CoverFocusTarget(frame: CGRect(x: 20, y: 20, width: 110, height: 40))
        let cover = ConversationTransitionCover(frame: pane.bounds)
        cover.image = NSImage(size: pane.bounds.size, flipped: false) { bounds in
            NSColor.white.setFill()
            bounds.fill()
            ("Previous conversation" as NSString).draw(at: CGPoint(x: 28, y: 320), withAttributes: [
                .font: NSFont.systemFont(ofSize: 18, weight: .semibold), .foregroundColor: NSColor.black,
            ])
            return true
        }
        let point = CGPoint(x: 40, y: 35)
        let incoming = CoverFocusTarget(frame: CGRect(x: 150, y: 20, width: 110, height: 40))
        pane.addSubview(target)
        pane.addSubview(incoming)
        window.contentView = pane
        window.makeFirstResponder(target)

        // Act
        cover.cover(pane, in: window)
        let hit = pane.hitTest(point)
        let focused = window.firstResponder
        let hidden = pane.isAccessibilityHidden()
        let focusDeferred = cover.deferFocus(incoming)
        try FrameGalleryPicture.write(pane, named: "conversation-switch-cover")
        cover.lift()

        // Assert
        #expect(hit === cover)
        #expect(focused === cover)
        #expect(hidden)
        #expect(pane.hitTest(point) === target)
        #expect(focusDeferred && window.firstResponder === incoming)
        #expect(!pane.isAccessibilityHidden())
    }
}

/// A key target whose focus is independent of the user's Full Keyboard Access preference.
private final class CoverFocusTarget: NSView {
    /// This stand-in always accepts keyboard focus.
    override var acceptsFirstResponder: Bool { true }
}
