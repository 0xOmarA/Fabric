import AppKit
import FabricComponents
import Testing

/// The header, divider and first-run action rows draw through the kit at measured sizes.
@MainActor
struct SetupDecorativeRowGalleryTests {
    /// The passive header centres its app mark and the divider clears both sides of its title.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func headerAndDividerLeaveTheirMeasuredClearance(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let image = NSImage(systemSymbolName: "person.crop.circle", accessibilityDescription: nil)
        let headerImage = SetupDecorativeRows.headingImage(image)
        let word = SetupFormLabel(text: NSAttributedString(string: "OR"))
        let header = SetupDecorativeRows.header(headerImage, side: ApplicationIdentityMetrics.iconSide)
        let divider = SetupDecorativeRows.divider(word, in: 400) { _ in .gray }
        let host = SetupPageLayoutView(frame: .zero, arrangement: .centred)
        let dark = appearance == .dark || appearance == .increasedDark
        host.applySurface(background: dark ? NSColor(white: 0.12, alpha: 1) : .white)
        host.install([header, divider])

        // Act
        let pixels = try #require(ComponentGallery.bitmap(size: CGSize(width: 600, height: 490), appearance: appearance) { _ in
            host.frame.size = CGSize(width: 600, height: 490)
            host.layoutRows()
            return host
        })
        try GalleryOutput.signIn.save(pixels, as: "setup-divider-\(appearance)")
        let rules = divider.views.filter { $0 !== word }.map(\.frame).sorted { $0.minX < $1.minX }

        // Assert
        #expect(headerImage.frame.size == CGSize(width: 36, height: 36))
        #expect(headerImage.frame.midX == host.bounds.midX && headerImage.frame.midY == SetupPageMetrics.headerCentre)
        #expect(rules.first?.height == 1 && rules.last?.height == 1)
        #expect(word.frame.minX - (rules.first?.maxX ?? 0) == 20)
        #expect((rules.last?.minX ?? 0) - word.frame.maxX == 20)
        #expect(!headerImage.isAccessibilityElement())
    }

    /// The action row uses a 12 pt line gap when the primary and secondary do not fit together.
    @Test(arguments: ComponentGalleryAppearance.allCases, [220.0, 460.0])
    func secondaryActionWrapsWithTheMeasuredGap(_ appearance: ComponentGalleryAppearance, width: Double) {
        // Arrange
        let primary = NSButton(title: "Continue", target: nil, action: nil)
        let copy = NSButton(title: "Copy", target: nil, action: nil)
        let size = CGSize(width: 200, height: 44)
        let slots = [
            SetupActionSlot(view: primary, size: size, gap: 0) { primary.frame = $0 },
            SetupActionSlot(view: copy, size: size, gap: 20) { copy.frame = $0 },
        ]
        let row = SetupDecorativeRows.actions(slots, width: width, lineHeight: 44)
        let host = SetupPageLayoutView(frame: .zero, arrangement: .step)
        host.install([row])

        // Act
        let proposed = CGSize(width: width + 40, height: 480)
        let pixels = ComponentGallery.bitmap(size: proposed, appearance: appearance) { _ in
            host.frame.size = proposed
            host.layoutRows()
            return host
        }

        // Assert
        #expect(pixels != nil)
        #expect(primary.frame.height == 44 && copy.frame.height == 44)
        if width == 220 {
            #expect(copy.frame.minY - primary.frame.maxY == 12)
            #expect(copy.frame.minX == primary.frame.minX)
        } else {
            #expect(copy.frame.minX - primary.frame.maxX == 20)
            #expect(copy.frame.minY == primary.frame.minY)
        }
    }
}
