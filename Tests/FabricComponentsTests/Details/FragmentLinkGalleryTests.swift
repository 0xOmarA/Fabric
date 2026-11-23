import AppKit
import FabricComponents
import Testing

/// A wrapped Details link takes only its own text fragments.
@MainActor
struct FragmentLinkGalleryTests {
    /// Native focus follows the link's text, and blank space between the lines sends no action.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func linkHitAreaFollowsItsFragments(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let link = FragmentLinkControl(text: "More information")
        let fragments = [CGRect(x: 24, y: 0, width: 60, height: 18), CGRect(x: 0, y: 24, width: 36, height: 18)]
        let size = CGSize(width: 84, height: 42)
        link.showFragments(local: fragments, inParent: fragments)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in link })
        let inside = link.hitTest(CGPoint(x: 30, y: 9))
        let below = link.hitTest(CGPoint(x: 70, y: 31))
        link.setFragmentHovered(true)

        // Assert
        #expect(bitmap.pixelsHigh == 84)
        #expect(inside === link && below == nil)
        #expect(link.isUnderlined && link.acceptsFirstMouse(for: nil))
        #expect(link.focusRingMaskBounds.size == size)
        #expect(link.accessibilityLabel() == "More information")
    }
}
