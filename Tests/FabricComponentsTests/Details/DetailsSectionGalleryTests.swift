import AppKit
import FabricComponents
import Testing

/// Conversation and profile cards use the same caption and bordered surface.
@MainActor
struct DetailsSectionGalleryTests {
    /// The border's inset is identical in plain cards and cards with a caption.
    @Test(arguments: [false, true], ComponentGalleryAppearance.allCases)
    func cardsFitTheirCaptionAndRows(captioned: Bool, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let caption = NSTextField(labelWithString: "Contact information")
        let first = NSTextField(labelWithString: "Display name")
        let second = NSTextField(labelWithString: "User ID")
        let section = DetailsSection(
            caption: captioned ? caption : nil,
            rows: [.init(first, height: { _ in 76 }), .init(second, height: { _ in 54 })], edgeLayer: CALayer()) { _, _, _, _ in }

        // Act
        let width: CGFloat = 324
        let size = CGSize(width: width, height: section.height(forWidth: width))
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            section.frame.size = size
            section.layoutSection(fill: .windowBackgroundColor, rule: .separatorColor, captionInk: .labelColor)
            return section
        })
        let firstFrame = first.convert(first.bounds, to: section)
        let secondFrame = second.convert(second.bounds, to: section)

        // Assert
        #expect(size.height == (captioned ? 153 : 131))
        #expect(bitmap.pixelsWide == 648)
        #expect(section.subviews.contains { $0 === caption } == captioned)
        #expect(firstFrame == CGRect(x: 0, y: captioned ? 23 : 1, width: width, height: 76))
        #expect(secondFrame.minY == firstFrame.maxY)
    }
}
