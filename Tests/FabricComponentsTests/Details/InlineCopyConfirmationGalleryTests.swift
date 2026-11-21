import AppKit
import FabricComponents
import Testing

/// Link confirmations remain in the sheet's column with no click target.
@MainActor
struct InlineCopyConfirmationGalleryTests {
    /// The capsule follows its own 24 pt height and leaves the pointer with the link.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func inlineConfirmationFitsItsTextAndDoesNotTakeTheClick(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let text = NSTextField(labelWithString: "Link copied")
        let edge = CALayer()
        let confirmation = InlineCopyConfirmation(
            label: text, edge: edge, placeEdge: { _, _, _, _ in }, colours: { _ in (.labelColor, .windowBackgroundColor, .separatorColor) })
        let size = confirmation.fittingSize

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in confirmation })
        let hit = confirmation.hitTest(CGPoint(x: size.width / 2, y: size.height / 2))

        // Assert
        #expect(bitmap.pixelsHigh == 48 && size.height == 24)
        #expect(size.width >= text.frame.width + 20)
        #expect(abs(text.frame.midX - size.width / 2) <= 0.5)
        #expect(confirmation.layer?.cornerRadius == 12)
        #expect(hit == nil)
    }
}
