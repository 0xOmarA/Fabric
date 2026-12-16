import AppKit
import FabricComponents
import Testing

/// The C42 preview uses the same rectangles to reserve the row and lay out the native card.
@MainActor
struct MessageLinkPreviewGalleryTests {
    /// Measures the same two text roles in the card's test gallery.
    static let title = LinkPreviewType(font: .systemFont(ofSize: 13, weight: .semibold), lineHeight: 16, lineLimit: 2)
    /// The body description uses the third line only if it has a reason to wrap.
    static let summary = LinkPreviewType(font: .systemFont(ofSize: 12), lineHeight: 15, lineLimit: 3)

    /// Every wide preview reserves the C42 crop at the same document width.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func aWideCropHasTheAuthoredHeight(appearance: ComponentGalleryAppearance, banner: Bool) throws {
        // Arrange
        let column: CGFloat = 420
        let size = CGSize(width: 200, height: banner ? 20 : 200)
        let image = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            let panel = MessageGalleryPictures.panel(CGRect(origin: .zero, size: size), fill: .systemTeal)
            panel.addSubview(MessageGalleryPictures.panel(
                CGRect(x: size.width / 3, y: 0, width: size.width / 3, height: size.height), fill: .systemIndigo))
            return panel
        }?.cgImage)
        let hide = NSButton()
        let card = MessageLinkPreview(frame: .zero, radius: 8, hideControl: hide, hideSymbol: { nil })

        // Act
        let layout = LinkPreviewLayout(
            column: column, siteLine: 16, title: "A new page", titleType: Self.title,
            summary: nil, summaryType: Self.summary, image: .wide)
        let picture = try #require(layout.image)
        card.show(
            layout, ink: LinkPreviewInk(
                site: NSAttributedString(string: "example.org"),
                title: Self.title.labelled("A new page", colour: .labelColor), summary: nil,
                image: image, fill: .controlBackgroundColor, edge: .separatorColor, skeleton: .controlColor))
        let bitmap = try #require(ComponentGallery.bitmap(size: layout.size, appearance: appearance) { _ in card })

        try GalleryOutput.composer.save(bitmap, as: "link-wide-\(appearance)-\(banner ? "banner" : "square")")

        // Assert
        #expect(GalleryInk.bands(of: hide) == 0)
        #expect(picture == CGRect(x: 10, y: 52, width: 400, height: 209.5))
        #expect(layout.size.height == picture.maxY + 10)
    }

    /// Native picture and Hide Preview mirror with the label without recalculating from a stale row width.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func theNativeCardMirrorsTheMeasuredPictureAndButton(appearance: ComponentGalleryAppearance, mirrored: Bool) throws {
        // Arrange
        let layout = LinkPreviewLayout(
            column: 236, siteLine: 16, title: "A preview with a long title", titleType: Self.title,
            summary: "Words in a narrow column", summaryType: Self.summary, image: .thumbnail)
        let hide = NSButton()
        hide.isBordered = false
        hide.imagePosition = .imageOnly
        let glyph = try #require(NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil))
        let card = MessageLinkPreview(frame: .zero, radius: 8, hideControl: hide, hideSymbol: { glyph })
        let picture = try #require(ComponentGallery.bitmap(size: CGSize(width: 40, height: 40), appearance: appearance) { _ in
            MessageGalleryPictures.panel(CGRect(x: 0, y: 0, width: 40, height: 40), fill: .systemTeal)
        }?.cgImage)

        // Act
        card.userInterfaceLayoutDirection = mirrored ? .rightToLeft : .leftToRight
        card.show(
            layout, ink: LinkPreviewInk(
                site: NSAttributedString(string: "example.org"),
                title: NSAttributedString(string: "A preview with a long title", attributes: Self.title.attributes(colour: .labelColor)),
                summary: NSAttributedString(string: "Words in a narrow column", attributes: Self.summary.attributes(colour: .labelColor)),
                image: picture, fill: .controlBackgroundColor, edge: .separatorColor, skeleton: .controlColor))
        card.updateHideControl(hovered: true, focused: false)
        let bitmap = try #require(ComponentGallery.bitmap(size: layout.size, appearance: appearance) { _ in card })

        try GalleryOutput.composer.save(bitmap, as: "link-thumbnail-\(appearance)-\(mirrored ? "rtl" : "ltr")")
        // Assert
        #expect(bitmap.pixelsWide == 472)
        #expect(!card.picture.isHidden)
        #expect(card.picture.frame == CGRect(x: mirrored ? 10 : 146, y: 32, width: 80, height: 80))
        #expect(hide.frame == CGRect(x: mirrored ? 4 : 212, y: 4, width: 20, height: 20))
        #expect(card.bounds.contains(hide.frame) && card.bounds.contains(card.picture.frame))
        #expect(!hide.frame.intersects(card.picture.frame))
    }

    /// Hide remains reachable at rest and its icon appears independently on hover and keyboard focus.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func hideIsDrawnOnHoverAndKeyboardFocus(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let layout = LinkPreviewLayout(
            column: 250, siteLine: 16, title: nil, titleType: Self.title,
            summary: nil, summaryType: Self.summary, image: nil)
        let hide = NSButton()
        let glyph = try #require(NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil))
        let card = MessageLinkPreview(frame: .zero, radius: 8, hideControl: hide, hideSymbol: { glyph })
        card.show(
            layout, ink: LinkPreviewInk(site: NSAttributedString(string: "example.org"), title: nil, summary: nil,
                                        image: nil, fill: .controlBackgroundColor, edge: .separatorColor, skeleton: .controlColor))

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: layout.size, appearance: appearance) { _ in card })
        card.updateHideControl(hovered: false, focused: false)
        let rest = hide.image
        card.updateHideControl(hovered: true, focused: false)
        let hover = hide.image
        card.updateHideControl(hovered: false, focused: true)
        let focus = hide.image

        // Assert
        #expect(!hide.isHidden && !hide.frame.isEmpty)
        #expect(rest == nil && hover === glyph && focus === glyph)
        #expect(card.picture.isHidden && bitmap.pixelsWide == 500)
    }
}
