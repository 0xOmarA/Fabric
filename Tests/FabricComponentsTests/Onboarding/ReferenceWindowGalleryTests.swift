import AppKit
import FabricComponents
import Testing

/// The source viewer in light and dark at the smaller reference-window measure.
@MainActor
struct ReferenceWindowGalleryTests {
    /// View Source displays the stored JSON as-is and keeps it selectable.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func sourceKeepsItsOriginalText(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 320, height: 292)
        let original = """
        {
          "event_id": "$preview:example.org",
          "type": "m.room.message",
          "content": {"body": "Meet at the launch review"}
        }
        """
        let view = ReferenceTextView(
            text: original, title: "Event source", font: .monospacedSystemFont(ofSize: 12, weight: .regular), size: size)

        // Act
        let shown = try #require(view.documentView as? NSTextView)
        let image = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view })
        try SetupGalleryPNG.write(image, name: "reference-source-\(appearance)")

        // Assert
        #expect(shown.string == original && shown.isSelectable && !shown.isEditable)
        #expect(shown.accessibilityLabel() == "Event source")
    }
}
