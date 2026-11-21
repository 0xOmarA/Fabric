import AppKit
import FabricComponents
import Testing

/// The Members tab's reading and group labels share the sheet's side alignment.
@MainActor
struct DetailsListLabelGalleryTests {
    /// A coverage notice sits higher than a group heading at the current pane width.
    @Test(arguments: [false, true], ComponentGalleryAppearance.allCases)
    func membersLabelUsesItsMeasuredPlacement(heading: Bool, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let label = NSTextField(labelWithString: heading ? "Joined · 3" : "Loading all members…")
        label.font = NSFont.systemFont(ofSize: heading ? 13 : 12.5)
        let row = DetailsListLabel(label: label, placement: heading ? .heading : .notice, inset: 28)
        let size = CGSize(width: 524, height: heading ? 28 : 24)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in row })

        // Assert
        #expect(bitmap.pixelsWide == 1048)
        #expect(label.frame.minX == 28 && label.frame.width == 468)
        #expect(label.frame.minY == (heading ? 8 : 2))
        #expect(label.font?.pointSize == (heading ? 13 : 12.5))
    }
}
