import AppKit
import Testing

@testable import FabricUI

/// `windowHit(at:)` answers for a point in window coordinates as the window's own hit test does, whether the window's
/// content view is flipped (the main window's `FieldView` is) or not (most test windows' are not): a view near the top of
/// the content is hit at its middle, and a view near the bottom at its. A point converted into a flipped content view
/// once came out mirrored top to bottom, which no unflipped test window could show.
@MainActor
@Suite(.serialized)
struct WindowHitTests {
    @Test(arguments: [true, false])
    func hitLandsOnTheViewUnderThePointInEitherOrientation(flipped: Bool) {
        // Arrange
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = OrientedView(flipped: flipped, frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        window.contentView = content
        let top = NSView(frame: NSRect(x: 20, y: flipped ? 10 : 250, width: 100, height: 40))
        let bottom = NSView(frame: NSRect(x: 20, y: flipped ? 250 : 10, width: 100, height: 40))
        content.addSubview(top)
        content.addSubview(bottom)
        let middle = { (view: NSView) -> CGPoint in
            let frame = view.convert(view.bounds, to: nil)
            return CGPoint(x: frame.midX, y: frame.midY)
        }

        // Act
        let hits = [top, bottom].map { view in
            if case .view(let hit) = content.windowHit(at: middle(view)) { hit === view } else { false }
        }
        window.close()

        // Assert
        #expect(middle(top).y > middle(bottom).y, "top lies above bottom in window coordinates")
        #expect(hits == [true, true], "\(hits)")
    }
}

/// A content view of a chosen orientation.
private final class OrientedView: NSView {
    let flippedContent: Bool

    init(flipped: Bool, frame: NSRect) {
        flippedContent = flipped
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        flippedContent
    }
}
