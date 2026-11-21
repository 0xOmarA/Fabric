import AppKit
import FabricComponents
import Testing

/// The native toolbar field and the conversation card use the package's search controls.
@MainActor
struct ToolbarSearchGalleryTests {
    /// A long idle token elides at the text edge and leaves the clear control visible.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func fieldStatesAndCard(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: ToolbarSearchMetrics.font)
        let style = ToolbarSearchStyle(
            font: font, expandedFont: NSFont.systemFont(ofSize: ToolbarSearchMetrics.expandedFont),
            glyph: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil),
            clearGlyph: NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)
        ) { _ in
            let band = NSColor.systemPurple.blended(withFraction: 0.55, of: .black) ?? .systemPurple
            return ToolbarSearchPalette(
                band: band, query: .white, hint: .white, body: .labelColor,
                meta: .secondaryLabelColor, clearInk: .white, tokenFill: .selectedContentBackgroundColor, tokenInk: .white)
        }
        let longText = "in:Planning-status-and-notes-for-the-next-release-candidate"
        let shortText = "from:@lee:example.org"
        let states = [("", false), (shortText, true), (longText, false)]
        let width: CGFloat = 216
        let height: CGFloat = 28
        let sample = NSView(frame: CGRect(x: 0, y: 0, width: width + 24, height: 112))
        var fields: [ToolbarSearchField] = []
        for (index, state) in states.enumerated() {
            let field = ToolbarSearchField(style: style, height: height, identifier: nil)
            field.placeholderString = "Search example.org"
            field.drawsAsPanelRow = state.1
            field.tokenizer = { text in
                text.isEmpty ? [] : [SearchFieldToken(range: NSRange(location: 0, length: text.utf16.count), kind: .conversation)]
            }
            field.stringValue = state.0
            field.frame = CGRect(x: 12, y: 2 + CGFloat(index) * 40, width: width, height: height)
            sample.addSubview(field)
            fields.append(field)
        }
        let pane = NSViewController()
        pane.view = Self.slot("Messages", y: 56, font: .systemFont(ofSize: 13))
        let card = ConversationCardSlotsController(pane: pane, headerHeight: 28)
        let header = NSViewController()
        header.view = Self.slot("Design review", y: 5, font: .systemFont(ofSize: 16, weight: .semibold))
        card.slots.fill(.header, with: header)
        card.showsHeader = true
        let cardSize = CGSize(width: 320, height: 112)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: sample.frame.size, appearance: appearance) { _ in
            Self.useBackdrop(sample, appearance: appearance)
            return sample
        })
        let cardBitmap = try #require(ComponentGallery.bitmap(size: cardSize, appearance: appearance) { _ in
            Self.useBackdrop(card.view, appearance: appearance)
            card.view.frame.size = cardSize
            card.viewDidLayout()
            return card.view
        })
        if let directory = ProcessInfo.processInfo.environment["FABRIC_SEARCH_PARTS_GALLERY"] {
            let url = URL(fileURLWithPath: directory).appendingPathComponent("toolbar-search-\(appearance).png")
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
            let cardURL = URL(fileURLWithPath: directory).appendingPathComponent("conversation-card-\(appearance).png")
            try #require(cardBitmap.representation(using: .png, properties: [:])).write(to: cardURL)
        }

        // Assert
        #expect(fields.last?.stringValue == longText)
        #expect(fields.last?.tokens.first?.range.length == longText.utf16.count)
        #expect(fields.last?.tokenShapes.first?.maxX ?? width <= width - ToolbarSearchMetrics.clearReach)
        #expect(header.view.frame.height == 28)
        #expect(pane.view.frame.minY == header.view.frame.maxY)
    }
    /// Places a sample label inside the slot supplied by a caller.
    private static func slot(_ text: String, y: CGFloat, font: NSFont) -> NSView {
        let parent = NSView()
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.sizeToFit()
        label.frame.origin = CGPoint(x: 12, y: y)
        parent.addSubview(label)
        return parent
    }

    /// Renders translucent ink over a window's real background colour.
    private static func useBackdrop(_ view: NSView, appearance: ComponentGalleryAppearance) {
        view.wantsLayer = true
        NSAppearance(named: appearance.appearance)?.performAsCurrentDrawingAppearance {
            view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
    }
}
