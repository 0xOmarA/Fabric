import AppKit
import FabricComponents
import Testing

/// The same Settings navigation glyph as its selected row gains and loses emphasis.
@MainActor
struct SettingsNavigationGlyphGalleryTests {
    /// The paint keeps the new ink even if the table cell still reports an emphasized background.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func inactiveGlyphReplacesItsSelectedInk(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let symbol = try #require(NSImage(systemSymbolName: "lock", accessibilityDescription: nil))
        let configured = try #require(symbol.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: 13, weight: .regular, scale: .medium)))
        let glyph = AppKitSettingsNavigationGlyph()
        glyph.cell?.backgroundStyle = .emphasized
        let size = CGSize(width: 17, height: 17)
        let inactive = NSColor(srgbRed: 0.2, green: 0.2, blue: 0.2, alpha: 1)

        // Act
        glyph.show(configured, ink: .white)
        let active = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in glyph })
        glyph.show(configured, ink: inactive)
        let quiet = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in glyph })
        let brightInk = Self.ink(in: active)
        let quietInk = Self.ink(in: quiet)

        // Assert
        #expect(glyph.image?.size == configured.size)
        #expect(glyph.image?.isTemplate == false)
        #expect(!glyph.isAccessibilityElement() && !glyph.allowsVibrancy)
        #expect(brightInk.contains { abs($0 - 1) < 0.03 })
        #expect(quietInk.contains { abs($0 - 0.2) < 0.03 })
        #expect(!quietInk.contains { $0 > 0.9 })
    }

    /// The opaque pixels of the glyph, ignoring its antialiasing and transparent surround.
    private static func ink(in bitmap: NSBitmapImageRep) -> [CGFloat] {
        (0..<bitmap.pixelsWide).flatMap { x in
            (0..<bitmap.pixelsHigh).compactMap { y in
                guard let colour = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), colour.alphaComponent > 0.98 else {
                    return nil
                }
                return colour.redComponent
            }
        }
    }
}
