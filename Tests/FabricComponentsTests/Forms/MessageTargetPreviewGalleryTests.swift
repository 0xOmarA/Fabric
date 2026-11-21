import AppKit
import FabricComponents
import Testing

/// C68 target previews share their border, words and portrait at the report and delete widths.
@MainActor
struct MessageTargetPreviewGalleryTests {
    /// The report and delete widths retain a full portrait and a capped, readable excerpt in every appearance.
    @Test(arguments: [372.0, 464.0], ComponentGalleryAppearance.allCases)
    func longTargetStaysInsideItsMeasuredPreview(width: Double, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let short = MessageTargetPreviewContent(sender: "Noor", time: "9:23 AM", text: "Travel plans")
        let longText = String(repeating: "A long message that stays inside the card. ", count: 40)
        let long = MessageTargetPreviewContent(sender: "Noor Haddad", time: "9:23 AM", text: longText)
        let picture = NSView()
        let view = MessageTargetPreviewView(
            short, portrait: picture,
            fonts: (.boldSystemFont(ofSize: 15), .systemFont(ofSize: 12), .systemFont(ofSize: 15)),
            colours: { (.labelColor, .secondaryLabelColor, .separatorColor) })

        // Act
        let shortHeight = view.measuredHeight(for: width)
        view.show(long)
        let fitted = CGSize(width: width, height: view.measuredHeight(for: width))
        let bitmap = try #require(ComponentGallery.bitmap(size: fitted, appearance: appearance) { _ in view })
        let pixels = CGSize(width: bitmap.pixelsWide, height: bitmap.pixelsHigh)

        // Assert
        #expect((60...72).contains(shortHeight) && shortHeight < fitted.height)
        #expect(fitted.height == 112)
        #expect(picture.frame == CGRect(x: 16, y: 13, width: 20, height: 20))
        #expect(pixels == CGSize(width: width * 2, height: 224))
        #expect(view.accessibilityRole() == .staticText)
        #expect(view.accessibilityLabel() == "Noor Haddad, 9:23 AM, \(longText)")
    }
}
