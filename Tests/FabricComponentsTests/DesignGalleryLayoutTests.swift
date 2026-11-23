import AppKit
import FabricComponents
import Testing

/// Covers the appearance-aware plates and the caption layout of a gallery sheet.
@MainActor
struct DesignGalleryLayoutTests {
    /// Swatches and filled type specimens fit below their captions on the same sheet.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func laysOutSwatchesAndTypeSpecimens(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 300, height: 132)
        let sheet = GallerySheetLayoutView(frame: CGRect(origin: .zero, size: size), padding: 12, captionHeight: 16) { _ in
            .windowBackgroundColor
        }
        let swatch = AppKitFormSurface(radius: 6, cornerCurve: .circular) { _ in
            (.systemTeal, .separatorColor, nil)
        }
        swatch.frame.size = CGSize(width: 64, height: 28)
        let specimen = AppKitFormSurface(radius: 6, cornerCurve: .circular) { _ in
            (.controlBackgroundColor, nil, nil)
        }
        specimen.frame.size = CGSize(width: 84, height: 28)
        let label = NSTextField(labelWithString: "Example")
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        label.sizeToFit()
        label.frame.origin = CGPoint(x: 10, y: 5)
        specimen.addSubview(label)
        let backdrop = Self.background()
        let otherBackdrop = Self.background()

        // Act
        sheet.add(swatch, caption: "Accent", font: .systemFont(ofSize: 12), ink: .labelColor,
                  background: backdrop, in: CGRect(x: 12, y: 12, width: 132, height: 92))
        sheet.add(specimen, caption: "Semibold", font: .systemFont(ofSize: 12), ink: .labelColor,
                  background: otherBackdrop, in: CGRect(x: 156, y: 12, width: 132, height: 92))
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in sheet })
        try MessageGalleryPictures.save(bitmap, as: "gallery-cells-\(appearance)")

        // Assert
        #expect(sheet.isFlipped && sheet.subviews.count == 6)
        #expect(swatch.frame == CGRect(x: 46, y: 40, width: 64, height: 28))
        #expect(specimen.frame == CGRect(x: 180, y: 40, width: 84, height: 28))
        #expect(swatch.layer?.cornerCurve == .circular)
        #expect(backdrop.frame == CGRect(x: 12, y: 12, width: 132, height: 92))
        let captions = sheet.subviews.compactMap { $0 as? NSTextField }
        #expect(captions.map(\.stringValue) == ["Accent", "Semibold"])
        #expect(captions.first?.frame == CGRect(x: 20, y: 16, width: 116, height: 16))
    }

    /// A rounded cell surface supplied by the gallery's palette.
    private static func background() -> AppKitFormSurface {
        AppKitFormSurface(radius: 8, cornerCurve: .circular) { _ in
            (.underPageBackgroundColor, .separatorColor, nil)
        }
    }
}
