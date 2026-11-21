import AppKit
import FabricComponents
import Testing

/// About, settings destinations and profiles use the same document and pane arrangement.
@MainActor
struct DetailsDocumentsGalleryTests {
    /// The card column keeps the first inset and row gap, including when a skeleton follows its final card.
    @Test(arguments: [false, true], ComponentGalleryAppearance.allCases)
    func cardColumnKeepsItsCardAndPlaceholderInsets(loading: Bool, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let document = DetailsCardDocument()
        let card = DetailsSection(style: .card, caption: nil, rows: [.init(NSView(), height: { _ in 76 })],
                                  edgeLayer: CALayer(), placeEdge: { _, _, _, _ in })
        let placeholder = NSView()
        document.addSubview(card)
        if loading {
            document.addSubview(placeholder)
        }
        let viewport = CGSize(width: 370, height: 120)

        // Act
        document.fitSections([card], viewport: viewport, columnWidth: 370, inset: 28,
                             placeholder: loading ? placeholder : nil, placeholderHeight: 32)
        let bitmap = try #require(ComponentGallery.bitmap(size: document.frame.size, appearance: appearance) { _ in document })

        // Assert
        #expect(bitmap.pixelsWide == 740)
        #expect(card.frame == CGRect(x: 28, y: 16, width: 314, height: 77))
        #expect(document.frame.height == (loading ? 165 : 120))
        if loading {
            #expect(placeholder.frame == CGRect(x: 28, y: 109, width: 314, height: 32))
        }
    }

    /// A card tint begins under the current header and disappears on a pushed page.
    @Test(arguments: [false, true], ComponentGalleryAppearance.allCases)
    func paneTintBeginsBelowTheHeader(tinted: Bool, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 400, height: 260)
        let pane = DetailsPaneSurface(frame: CGRect(origin: .zero, size: size)) { _ in (.white, .gray) }
        pane.tinted = tinted
        pane.bodyTop = 105

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in pane })
        let body = try #require(pane.layer?.sublayers?.first)

        // Assert
        #expect(bitmap.pixelsHigh == 520)
        #expect(body.frame.height == 155 && body.frame.width == 400)
        #expect(body.isHidden != tinted)
        #expect(pane.layer?.backgroundColor == NSColor.white.cgColor)
    }
}
