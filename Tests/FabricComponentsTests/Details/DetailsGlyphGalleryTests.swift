import AppKit
import FabricComponents
import Testing

/// Details artwork stays within the same measured slots in each profile and heading.
@MainActor
struct DetailsGlyphGalleryTests {
    /// Changing an intrinsic icon side would change the button or text attachment that measures it.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func detailsArtworkKeepsItsIntrinsicSize(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let artwork: [(NSImage, CGSize)] = [
            (DetailsGlyphs.filledLock(height: 18), CGSize(width: 15, height: 18)),
            (DetailsGlyphs.filledLock(height: DetailsGlyphMetrics.valueLock), CGSize(width: 10, height: 12)),
            (DetailsGlyphs.ringingBell(), CGSize(width: 14, height: 14)),
            (DetailsGlyphs.verticalEllipsis(), CGSize(width: 16, height: 16)),
            (DetailsGlyphs.roundBubble(), CGSize(width: 14, height: 14)),
            (DetailsGlyphs.clock(), CGSize(width: 18, height: 18)),
            (DetailsGlyphs.clock(side: ProfileIdentityLines.clockSide), CGSize(width: 12, height: 12)),
            (DetailsGlyphs.personPlus(), CGSize(width: 20, height: 18)),
        ]

        // Act
        let rendered = try artwork.map { icon, size in
            try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
                let view = NSImageView(image: icon)
                view.contentTintColor = .labelColor
                return view
            })
        }

        // Assert
        for ((icon, size), bitmap) in zip(artwork, rendered) {
            #expect(icon.isTemplate && icon.size == size)
            #expect(bitmap.pixelsHigh == Int(size.height * 2))
            let alpha = (0..<bitmap.pixelsWide).contains { x in
                (0..<bitmap.pixelsHigh).contains { y in (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.25 }
            }
            #expect(alpha)
        }
    }
}
