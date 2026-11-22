import AppKit
import FabricComponents
import Testing

/// A file's 36 pt lead under a search result and in the Files results: its glyph until the conversation has its
/// picture, then the picture filling the rounded square (C-62).
@MainActor
struct SearchFileLeadGalleryTests {
    /// The glyph sits in the middle of an empty square; the picture fills the square and replaces the glyph, and the glyph
    /// comes back when the picture goes.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func pictureReplacesTheGlyphInTheSameSquare(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        _ = NSApplication.shared
        let symbol = try #require(NSImage(systemSymbolName: "doc.text.fill", accessibilityDescription: nil))
        let picture = try #require(try Self.picture(NSColor(srgbRed: 0.92, green: 0.45, blue: 0.1, alpha: 1)))
        let look: (NSAppearance) -> SearchFileLeadView.Look = { _ in SearchFileLeadView.Look(glyph: .secondaryLabelColor, edge: .separatorColor) }
        let document = SearchFileLeadView(.glyph(symbol), looks: look)
        let photo = SearchFileLeadView(.glyph(symbol), looks: look)
        let returned = SearchFileLeadView(.picture(picture), looks: look)

        // Act
        photo.show(.picture(picture))
        returned.show(.glyph(symbol))
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 140, height: 44), appearance: appearance) { _ in
            let panel = NSView()
            for (index, lead) in [document, photo, returned].enumerated() {
                lead.frame = CGRect(x: 4 + CGFloat(index) * 48, y: 4, width: 36, height: 36)
                panel.addSubview(lead)
            }
            return panel
        })
        try FrameGalleryPicture.write(bitmap, named: "file-lead-\(appearance)")

        // Assert
        #expect(!document.showsPicture && photo.showsPicture && !returned.showsPicture)
        let pixels = try GalleryPixels(bitmap)
        let scale = CGFloat(pixels.width) / 140
        let middle = pixels.colour(x: Int(scale * 70), y: Int(scale * 22))
        let isPicture: (NSColor) -> Bool = { $0.redComponent > 0.8 && $0.greenComponent > 0.3 && $0.greenComponent < 0.6 && $0.blueComponent < 0.25 }
        #expect(isPicture(middle))
        let corner = pixels.colour(x: Int(scale * 52), y: Int(scale * 4))
        #expect(abs(corner.redComponent - middle.redComponent) > 0.05 || abs(corner.blueComponent - middle.blueComponent) > 0.05)
        for x in [22, 118] {
            let glyphMiddle = pixels.colour(x: Int(scale * CGFloat(x)), y: Int(scale * 22))
            #expect(!isPicture(glyphMiddle))
        }
    }

    /// A solid picture of `colour`, as a decoded file picture, rendered by the gallery itself.
    static func picture(_ colour: NSColor) throws -> CGImage? {
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 36, height: 36), appearance: .light) { _ in
            let fill = NSBox()
            fill.boxType = .custom
            fill.borderWidth = 0
            fill.fillColor = colour
            fill.titlePosition = .noTitle
            return fill
        })
        return bitmap.cgImage
    }
}
