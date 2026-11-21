import AppKit
import FabricComponents
import Testing

/// The resting Sharing disclosure's marker leaves the row's spoken content to its title and count.
@MainActor
struct DetailsDisclosureMarkGalleryTests {
    /// A 15 pt decorative mark supports every appearance without adding an independent accessibility element.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func disclosureHasItsRestingNavigationMark(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let image = NSImage(systemSymbolName: "bubble.left.and.bubble.right", accessibilityDescription: nil)
        let mark = DetailsDisclosureMark(image: image)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: mark.intrinsicContentSize, appearance: appearance) { _ in mark })

        // Assert
        #expect(mark.image != nil)
        #expect(bitmap.pixelsWide == 30 && bitmap.pixelsHigh == 30)
        #expect(!mark.isAccessibilityElement())
    }
}
