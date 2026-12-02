import AppKit
import FabricComponents
import Testing

/// The native toolbar field and the conversation card use the package's search controls.
@MainActor
struct ToolbarSearchGalleryTests {
    /// A long idle token becomes a summary and leaves the clear control visible.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func fieldStatesAndCard(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: ToolbarSearchMetrics.font)
        let token = Self.referenceToken(appearance)
        let style = ToolbarSearchStyle(
            font: font, expandedFont: NSFont.systemFont(ofSize: ToolbarSearchMetrics.expandedFont),
            glyph: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil),
            clearGlyph: NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)
        ) { _ in
            let band = NSColor.systemPurple.blended(withFraction: 0.55, of: .black) ?? .systemPurple
            return ToolbarSearchPalette(
                band: band, query: .white, hint: .white, body: .labelColor,
                meta: .secondaryLabelColor, clearInk: .white, tokenFill: token.fill, tokenInk: token.ink)
        }
        let queryText = "budget "
        let longText = queryText + "in:#" + String(repeating: "quarterly-planning-", count: 12) + "rooms"
        let shortText = "in:#lab"
        let states: [(String, Bool, CGFloat)] = [("", false, 214), (shortText, true, 320), (longText, false, 214), (longText, false, 400)]
        let height: CGFloat = 28
        let sample = NSView(frame: CGRect(x: 0, y: 0, width: 424, height: 152))
        var fields: [ToolbarSearchField] = []
        for (index, state) in states.enumerated() {
            let field = ToolbarSearchField(style: style, height: height, identifier: nil)
            field.placeholderString = "Search example.org"
            field.drawsAsPanelRow = state.1
            field.tokenizer = { text in
                let start = text.hasPrefix(queryText) ? queryText.utf16.count : 0
                return text.isEmpty ? [] : [SearchFieldToken(range: NSRange(location: start, length: text.utf16.count - start), kind: .conversation)]
            }
            field.stringValue = state.0
            field.frame = CGRect(x: 12, y: 2 + CGFloat(index) * 40, width: state.2, height: height)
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
        let pixels = try GalleryPixels(bitmap)
        let scale = CGFloat(pixels.width) / sample.bounds.width
        let fillBlue = token.fill.blueComponent - token.fill.redComponent
        let inkBlue = token.ink.blueComponent - token.ink.redComponent
        let inkThreshold = (fillBlue + inkBlue) / 2
        for field in fields.suffix(2) {
            #expect(field.stringValue == longText)
            #expect(field.tokenShapes.isEmpty)
            #expect(field.idleLayout(in: field.bounds).storage.string == "budget  +1 filter")
        }
        for field in fields[1..<2] {
            let shape = try #require(field.tokenShapes.first)
            #expect(field.stringValue == shortText)
            #expect(shape.maxX <= field.bounds.width - ToolbarSearchMetrics.clearReach)
            let drawn = field.convert(shape, to: sample).insetBy(dx: 5, dy: 2)
            try #require(drawn.width > 1 && drawn.height > 1)
            let columns = Int(drawn.minX * scale)..<Int(drawn.maxX * scale)
            let rows = (pixels.height - Int(drawn.maxY * scale))..<(pixels.height - Int(drawn.minY * scale))
            let blueInk = columns.filter { x in
                rows.contains { y in
                    let pixel = pixels.colour(x: x, y: y)
                    return pixel.blueComponent - pixel.redComponent > inkThreshold
                }
            }
            #expect(blueInk.count >= 20, "Glyph strokes are visible along the token in the \(field.bounds.width) pt field")
        }
        #expect(header.view.frame.height == 28)
        #expect(pane.view.frame.minY == header.view.frame.maxY)
    }

    /// The C63 reference distinguishes the token's blue ink from its fill in every appearance.
    private static func referenceToken(_ appearance: ComponentGalleryAppearance) -> (fill: NSColor, ink: NSColor) {
        let colours: (UInt32, UInt32) = switch appearance {
        case .light: (0xEBF7FC, 0x2E639E)
        case .dark: (0x0B364B, 0x59A8C5)
        case .increasedLight: (0xEBF7FC, 0x1F4E80)
        case .increasedDark: (0x082C3E, 0x8CCDEB)
        }
        /// Reads one measured colour in the reference's sRGB space.
        func color(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
        return (color(colours.0), color(colours.1))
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
