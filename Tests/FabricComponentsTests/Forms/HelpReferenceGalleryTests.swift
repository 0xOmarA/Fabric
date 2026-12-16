import AppKit
import FabricComponents
import Testing

/// The compact Help window keeps reference text selectable as it wraps into the native document.
@MainActor
struct HelpReferenceGalleryTests {
    /// The reference retains menu order and reads in the secondary window's appearance.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func theCompactHelpDocumentRemainsSelectable(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 320, height: 292)
        let guide = """
        Keyboard shortcuts

        File › New Message  ⌘N
        View › Next Conversation  ⌃Tab
        Window › Show Main Window  ⌘1
        """
        let content = ReferenceTextView(
            text: guide, title: "Fabric Help",
            font: NSFont.userFont(ofSize: 0) ?? .systemFont(ofSize: NSFont.systemFontSize), size: size)

        // Act
        let document = try #require(content.documentView as? NSTextView)
        let image = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in content })
        try GalleryOutput.composer.save(image, as: "help-reference-\(appearance)")

        // Assert
        #expect(document.isSelectable && !document.isEditable)
        #expect(document.string == guide && document.accessibilityLabel() == "Fabric Help")
        #expect(image.pixelsWide == 640 && image.pixelsHigh == 584)
    }
}
