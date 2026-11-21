import AppKit
import FabricComponents
import Testing

/// The shell fallback gallery presents either one centered wrapping line or an empty slot.
@MainActor
struct CenteredStatusLineGalleryTests {
    /// A page replacing the fallback removes the text from both drawing and accessibility.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func removingTheFallbackHidesItsLabel(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let fallback = CenteredStatusLine("Starting the window", color: .secondaryLabelColor)
        let area = CGRect(x: 0, y: 24, width: 160, height: 96)
        fallback.center(in: area, region: .sidebar)
        let label = fallback.label
        let before = (frame: label.frame, words: label.stringValue, isHidden: label.isHiddenOrHasHiddenAncestor)

        // Act
        let size = CGSize(width: 400, height: 120)
        let dark = appearance == .dark || appearance == .increasedDark
        let picture = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            let host = NSView()
            host.wantsLayer = true
            host.layer?.backgroundColor = (dark ? NSColor.black : .white).cgColor
            let sidebar = ViewSlotController(content: fallback)
            host.addSubview(sidebar.view)
            let conversation = CenteredStatusLine("No conversation selected", color: .labelColor)
            conversation.center(in: CGRect(x: 160, y: 24, width: 240, height: 96), region: .conversation)
            host.addSubview(conversation)
            return host
        })
        try FrameGalleryPicture.write(picture, named: "shell-centered-status-\(appearance)")
        fallback.show(nil)

        // Assert
        #expect(fallback.frame == CGRect(x: 12, y: 52, width: 136, height: 40))
        #expect(before.frame == fallback.bounds)
        #expect(before.words == "Starting the window")
        #expect(!before.isHidden)
        #expect(label.isHiddenOrHasHiddenAncestor)
        #expect(label.stringValue.isEmpty)
    }
}
