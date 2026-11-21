import AppKit
import FabricComponents
import Testing

/// The C63 idle field keeps overlong token paint away from the toolbar controls.
@MainActor
struct SearchFieldViewportGalleryTests {
    /// Paint deliberately larger than the viewport still leaves both toolbar controls visible.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func idleTokenPaintStopsBeforeTheClearButton(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let field = CGRect(x: 8, y: 8, width: 100, height: 28)
        let text = CGRect(x: 37, y: 15, width: 45, height: 14)
        let viewport = SearchFieldViewport(frame: field, radius: 6)
        let bitmap = try #require(ComponentGallery.blankBitmap(pixelsWide: 116, pixelsHigh: 44))
        let graphics = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        let native = try #require(NSAppearance(named: appearance.appearance))

        // Act
        let container = viewport.idleContainer(in: text, inset: 2, padding: 2)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        native.performAsCurrentDrawingAppearance {
            viewport.drawIdleText(in: text) {
                NSColor.labelColor.withAlphaComponent(1).setFill()
                CGRect(x: 0, y: 10, width: 116, height: 12).fill()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        try FrameGalleryPicture.write(bitmap, named: "idle-search-viewport-\(appearance)")

        // Assert
        #expect(container.size.width == 41)
        #expect(container.maximumNumberOfLines == 1)
        #expect(container.lineBreakMode == .byTruncatingTail)
        #expect(!viewport.outline.contains(field.origin))
        #expect(bitmap.colorAt(x: 53, y: 28)?.alphaComponent == 1)
        #expect(bitmap.colorAt(x: 24, y: 28)?.alphaComponent == 0)
        #expect(bitmap.colorAt(x: 93, y: 28)?.alphaComponent == 0)
        #expect(bitmap.colorAt(x: 112, y: 28)?.alphaComponent == 0)
    }
}
