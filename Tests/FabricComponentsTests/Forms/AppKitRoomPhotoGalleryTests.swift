import AppKit
import FabricComponents
import Testing

/// The room photo editor's shared layout in read-only and editable states.
@MainActor
struct AppKitRoomPhotoGalleryTests {
    /// The existing 96 pt picture keeps its centre and Edit overlaps its bottom edge.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func profilePortraitKeepsItsSizeAndCentredOverlay(appearance: ComponentGalleryAppearance, editable: Bool) throws {
        // Arrange
        let portrait = NSView()
        let edit = editable ? NSButton(title: "Edit", target: nil, action: nil) : nil
        edit?.translatesAutoresizingMaskIntoConstraints = false
        edit?.heightAnchor.constraint(equalToConstant: 22).isActive = true
        let layout = AppKitRoomPhotoEditorLayout.make(portrait: portrait, edit: edit)
        let expected = CGSize(width: 372, height: editable ? 107 : 96)
        layout.widthAnchor.constraint(equalToConstant: expected.width).isActive = true

        // Act
        let height = layout.fittingSize.height
        let draw = try #require(ComponentGallery.bitmap(size: expected, appearance: appearance) { _ in layout })
        let shown = portrait.frame

        // Assert
        #expect(height == expected.height && draw.pixelsWide == 744)
        #expect(shown.size == CGSize(width: 96, height: 96))
        #expect(shown.midX == expected.width / 2)
        if let edit {
            let target = edit.alignmentRect(forFrame: edit.frame)
            #expect(abs(target.midX - shown.midX) <= 0.5)
            #expect(abs(target.midY - shown.minY) <= 0.5)
        }
    }
}
