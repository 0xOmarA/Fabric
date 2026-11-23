import AppKit
import FabricComponents
import Testing

/// The shared glass jumps and the inline edit cover in transcript context.
@MainActor
struct TranscriptOverlaysGalleryTests {
    /// Draws each jump kind and the highlighted edit surface in light, dark and both contrast settings.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func transcriptOverlaysFollowTheirContent(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let dark = appearance == .dark || appearance == .increasedDark
        let card = dark ? NSColor(srgbRed: 26 / 255, green: 29 / 255, blue: 33 / 255, alpha: 1) : .white
        let edit = NSColor(
            srgbRed: 242 / 255, green: 199 / 255, blue: 68 / 255, alpha: appearance.increasedContrast ? 0.3 : 0.2)
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let down = GlassJumpCapsule(font: font, height: TranscriptOverlayMetrics.unreadHeight, symbolPosition: .trailing)
        let up = GlassJumpCapsule(font: font, height: TranscriptOverlayMetrics.unreadHeight, symbolPosition: .trailing)
        let mentions = GlassJumpCapsule(font: font, height: TranscriptOverlayMetrics.unreadHeight, symbolPosition: .leading)
        let editor = NSTextField(string: "Update the design review agenda")
        editor.font = .systemFont(ofSize: 14)
        editor.frame = CGRect(x: 66, y: 12, width: 345, height: 24)
        let cover = InlineEditCover(editor: editor, textColumn: 62, background: card, highlight: edit)
        cover.frame = CGRect(x: 0, y: 20, width: 440, height: 50)

        // Act
        Self.show(down, text: "1 New Message", symbol: "arrow.down", spoken: "1 New Message")
        let forOne = down.intrinsicContentSize.width
        Self.show(down, text: "12 New Messages", symbol: "arrow.down", spoken: "12 New Messages")
        Self.show(up, text: "3 unread messages", symbol: "arrow.up", spoken: "3 unread messages")
        Self.show(mentions, text: "2", symbol: "at", spoken: "2 unread mentions")
        up.contentView?.userInterfaceLayoutDirection = .rightToLeft

        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 440, height: 128), appearance: appearance) { _ in
            let surface = NSView()
            surface.wantsLayer = true
            surface.layer?.backgroundColor = card.cgColor
            var x: CGFloat = 16
            for capsule in [down, up, mentions] {
                capsule.frame.origin = CGPoint(x: x, y: 86)
                surface.addSubview(capsule)
                x = capsule.frame.maxX + 12
            }
            surface.addSubview(cover)
            return surface
        })
        if let directory = ProcessInfo.processInfo.environment["FABRIC_SEARCH_PARTS_GALLERY"] {
            let url = URL(fileURLWithPath: directory).appendingPathComponent("transcript-overlays-\(appearance).png")
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
        }
        let ink = down.title.frame.insetBy(dx: 2, dy: 0).union(down.arrow.frame)

        // Assert
        #expect(down.intrinsicContentSize.width > forOne)
        #expect(down.button.accessibilityLabel() == "12 New Messages")
        #expect(mentions.button.cell?.accessibilityLabel() == "2 unread mentions")
        #expect(down.button.frame == down.bounds)
        #expect(down.title.frame.maxX < down.arrow.frame.minX)
        #expect(up.arrow.frame.maxX < up.title.frame.minX)
        #expect(mentions.arrow.frame.maxX < mentions.title.frame.minX)
        #expect(abs(ink.minX - (down.bounds.maxX - ink.maxX)) <= 1)
        #expect(cover.hitTest(CGPoint(x: 12, y: 27)) === cover)
        #expect(cover.hitTest(CGPoint(x: 100, y: 39)) === editor)
        #expect(cover.hitTest(CGPoint(x: 12, y: 90)) == nil)
        #expect(cover.accessibilityChildren()?.isEmpty == true)
    }

    /// Updates the jump with the same sized symbols used in the transcript.
    private static func show(_ capsule: GlassJumpCapsule, text: String, symbol: String, spoken: String) {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        capsule.show(text: text, symbol: image, spoken: spoken, toolTip: spoken, ink: .labelColor)
    }
}
