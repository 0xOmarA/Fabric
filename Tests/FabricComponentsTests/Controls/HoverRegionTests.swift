import AppKit
import FabricComponents
import Testing

/// A tracking overlay reports only changes and leaves the original control's hit area and accessibility intact.
@MainActor
struct HoverRegionTests {
    /// Disabling or detaching a region clears hover. Repeated movement inside it sends no duplicate state.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func disabledAndDetachedRegionsDropHover(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 40, height: 24)
        let view = ControlHoverView(frame: CGRect(origin: .zero, size: size))
        let point = CGPoint(x: 12, y: 8)
        var states: [Bool] = []
        view.changed = { hovered, _ in states.append(hovered) }

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view })
        view.follow(at: point)
        view.follow(at: point)
        view.enabled = false
        view.follow(at: point)
        let whileDisabled = view.inside
        view.enabled = true
        view.follow(at: point)
        view.viewWillMove(toWindow: nil)

        // Assert
        #expect(states == [true, false, true, false] && !whileDisabled && !view.inside)
        #expect(view.hitTest(point) == nil && !view.isAccessibilityElement())
        #expect(bitmap.colorAt(x: 0, y: 0)?.alphaComponent == 0)
    }
}
