import AppKit
import FabricComponents
import Testing

/// The card around channel details and the ruled profile section use the same row placement.
@MainActor
struct DetailsSectionGalleryTests {
    /// The bordered card keeps the top inset, while the profile variant reserves space around its caption.
    @Test(arguments: [false, true], ComponentGalleryAppearance.allCases)
    func cardsAndSectionsFitTheirRows(profile: Bool, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let caption = NSTextField(labelWithString: "Contact information")
        let first = NSTextField(labelWithString: "Display name")
        let second = NSTextField(labelWithString: "User ID")
        let section = DetailsSection(
            style: profile ? .section(inset: 14) : .card, caption: caption,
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
        #expect(size.height == (profile ? 176 : 153))
        #expect(bitmap.pixelsWide == 648)
        #expect(caption.frame.minX == (profile ? 14 : 0))
        #expect(firstFrame == CGRect(x: 0, y: profile ? 38 : 23, width: width, height: 76))
        #expect(secondFrame.minY == firstFrame.maxY)
    }
}
