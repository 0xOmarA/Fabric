import AppKit
import FabricComponents
import Testing

/// Measures the reaction picker from the actual grid, category controls and preview rather than a separate drawing.
@MainActor
struct ReactionEmojiPickerGalleryTests {
    /// Offers a taller emoji alongside seven neighbouring cells and a following section.
    static let smileys = ReactionEmojiGrid.Section(
        title: "Smileys", emoji: ["🧙‍♀️", "🙂", "🥳", "😂", "😅", "😍", "😴", "🙃"].map { .init(key: $0, name: "Reaction") })
    /// Gives the scroll viewport a different complete section to observe.
    static let nature = ReactionEmojiGrid.Section(
        title: "Nature", emoji: [.init(key: "🌳", name: "Deciduous tree")])

    /// Draws the kit grid with its real colour emoji font and a visible hover or keyboard fill.
    static func makeGrid(width: CGFloat = 344) -> ReactionEmojiGrid {
        let grid = ReactionEmojiGrid(
            label: "Emoji", font: { NSFont(name: "AppleColorEmoji", size: $0) ?? NSFont.systemFont(ofSize: $0) },
            titleAttributes: { [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor] },
            selectionInk: { NSColor.systemBlue }, screenFrame: { _, rect in rect })
        grid.frame.size.width = width
        return grid
    }

    /// A23 keeps the chosen font at 28 pt inside complete 36 pt cells in every appearance.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func fullGridPaintsTwentyEightPointGlyphsInThirtySixPointCells(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let grid = Self.makeGrid()
        let first = ReactionEmojiGridLayout.Slot(section: 0, index: 0)
        let second = ReactionEmojiGridLayout.Slot(section: 0, index: 1)

        // Act
        grid.show([Self.smileys, Self.nature])
        let bitmap = try #require(ComponentGallery.bitmap(size: grid.frame.size, appearance: appearance) { _ in grid })
        let firstFrame = grid.measurement.frame(of: first)
        let secondFrame = grid.measurement.frame(of: second)
        let scale = CGFloat(bitmap.pixelsWide) / grid.bounds.width
        let secondCellInk = (Int(secondFrame.minX * scale)..<Int(secondFrame.maxX * scale)).compactMap {
            bitmap.colorAt(x: $0, y: Int(secondFrame.midY * scale))
        }

        // Assert
        try MessageGalleryPictures.save(bitmap, as: "reaction-picker-grid-\(appearance)")
        #expect(grid.glyphFont.fontName == "AppleColorEmoji")
        #expect(grid.glyphFont.pointSize == 28)
        #expect(firstFrame.size == CGSize(width: 36, height: 36))
        #expect(firstFrame.maxX == secondFrame.minX)
        #expect(secondCellInk.filter { $0.alphaComponent > 0.8 }.count > 20)
    }

    /// A24 centres 288 points of cells in the 344 point card and in a clip with a reserved scroller.
    @Test func centresTheCellsAndGivesEmptyInsetsNoHitTarget() {
        // Arrange
        let grid = Self.makeGrid()
        let first = ReactionEmojiGridLayout.Slot(section: 0, index: 0)
        let last = ReactionEmojiGridLayout.Slot(section: 0, index: 7)

        // Act
        grid.show([Self.smileys])
        let overlayEdges = (grid.measurement.frame(of: first).minX, 344 - grid.measurement.frame(of: last).maxX)
        let outside = CGPoint(x: overlayEdges.0 - 0.1, y: grid.measurement.frame(of: first).midY)
        let hit = grid.emoji(at: outside)
        grid.frame.size.width = 330
        grid.relayout()
        let reservedEdges = (grid.measurement.frame(of: first).minX, 330 - grid.measurement.frame(of: last).maxX)

        // Assert
        #expect(overlayEdges.0 == 28 && overlayEdges.1 == 28)
        #expect(reservedEdges.0 == 21 && reservedEdges.1 == 21)
        #expect(hit == nil)
    }

    /// A25 keeps the generated shortcode visible in a separate style after the readable name.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func previewFitsSeparateGlyphNameAndShortcode(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let footer = ReactionPickerFooter(
            glyphFont: try #require(NSFont(name: "AppleColorEmoji", size: ReactionPickerFooter.glyphPointSize)),
            nameFont: NSFont.systemFont(ofSize: ReactionPickerFooter.namePointSize, weight: .semibold),
            shortcodeFont: NSFont.systemFont(ofSize: ReactionPickerFooter.shortcodePointSize),
            nameInk: .labelColor, shortcodeInk: .secondaryLabelColor)
        let content = ReactionPickerFooter.Content(glyph: "🎉", name: "Party Popper", shortcode: ":tada:")

        // Act
        footer.show(content)
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 344, height: 40), appearance: appearance) { _ in footer })
        let measured = [footer.glyph, footer.name, footer.shortcode].map(\.frame)

        // Assert
        try MessageGalleryPictures.save(bitmap, as: "reaction-picker-preview-\(appearance)")
        #expect(bitmap.pixelsHigh >= 40)
        #expect(footer.glyph.font?.pointSize == 24 && footer.name.font?.pointSize == 13 && footer.shortcode.font?.pointSize == 12)
        #expect(footer.name.stringValue == "Party Popper" && footer.shortcode.stringValue == ":tada:")
        #expect(footer.name.frame.minX > footer.glyph.frame.maxX && footer.shortcode.frame.minX > footer.name.frame.maxX)
        #expect(footer.shortcode.fittingSize.width <= footer.shortcode.frame.width)
        #expect(measured.allSatisfy { footer.bounds.contains($0) && $0.width > 0 })
    }

    /// A32 keeps the 2 pt bar centred on the first complete category as the viewport scrolls.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func categoryIndicatorFollowsTheFirstCompleteSection(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let grid = Self.makeGrid()
        grid.show([Self.smileys, Self.nature])
        let strip = ReactionPickerCategories(
            items: [StripItem(id: "Smileys", title: "Smileys"), StripItem(id: "Nature", title: "Nature")],
            icon: .secondaryLabelColor, tint: .systemBlue, underlineHeight: 2)
        let bounds = CGRect(x: 0, y: 0, width: 344, height: 40)

        // Act
        strip.frame = bounds
        strip.showActive(grid.visibleSection(in: CGRect(x: 0, y: 0, width: 344, height: 75)))
        strip.layoutSubtreeIfNeeded()
        let firstMark = try #require(strip.indicatorFrame)
        strip.showActive(grid.visibleSection(in: CGRect(x: 0, y: 5, width: 344, height: 100)))
        let bitmap = try #require(ComponentGallery.bitmap(size: bounds.size, appearance: appearance) { _ in strip })
        let nextMark = try #require(strip.indicatorFrame)
        let nextButton = try #require(strip.subviews.compactMap { $0 as? NSButton }.last)

        // Assert
        #expect(firstMark.height == 2 && nextMark.height == 2)
        #expect(strip.active == "Nature")
        #expect(nextMark.midX > firstMark.midX && nextMark.midX == nextButton.frame.midX)
        let pixelX = Int(nextMark.midX * CGFloat(bitmap.pixelsWide) / bounds.width)
        let inkNearEdge = [1, bitmap.pixelsHigh - 2].contains {
            (bitmap.colorAt(x: pixelX, y: $0)?.alphaComponent ?? 0) > 0.5
        }
        #expect(inkNearEdge)
    }

    /// A39 holds a keyboard result and preview before the mouse enters, then clears both for an empty search.
    @Test func searchPreviewsItsSelectedCellWithoutAMouse() throws {
        // Arrange
        let grid = Self.makeGrid()
        var changes: [String?] = []
        grid.onPreview = { changes.append($0?.key) }

        // Act
        grid.show([Self.nature], previewsFirst: true)
        let highlight = try #require(grid.selectedHighlight)
        let cell = try #require(grid.selectedFrame)
        let preview = grid.preview
        grid.show([])

        // Assert
        #expect(highlight.size == CGSize(width: 32, height: 32))
        #expect(highlight.midX == cell.midX && highlight.midY == cell.midY)
        #expect(preview?.key == "🌳")
        #expect(changes == ["🌳", nil] && grid.selectedHighlight == nil)
    }
    /// The card's category, editor, and grid stay distinct at the reduced window height.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func cardKeepsTheCategoryAndSearchAboveTheGrid(appearance: ComponentGalleryAppearance, searching: Bool) throws {
        // Arrange
        let bounds = CGRect(x: 0, y: 0, width: 344, height: 360)
        let layout = ReactionPickerChromeLayout(bounds: bounds)
        let chrome = ReactionPickerChrome(
            searchSymbol: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        ) {
            .init(fill: .windowBackgroundColor, edge: .separatorColor, searchEdge: .separatorColor, symbol: .secondaryLabelColor)
        }
        let search = ReactionSearchField(string: searching ? "tree" : "")
        search.style(
            placeholder: "Search all emoji", font: .systemFont(ofSize: 15), ink: .labelColor, placeholderInk: .secondaryLabelColor)
        let icons = [
            ("Frequently used", "clock"), ("Smileys", "face.smiling"), ("Nature", "leaf"), ("Food", "fork.knife"),
            ("Activity", "sportscourt"), ("Travel", "car"), ("Objects", "lightbulb"), ("Symbols", "heart"), ("Flags", "flag"),
        ]
        let categories = ReactionPickerCategories(
            items: icons.map { title, symbol in
                StripItem(id: title, title: title, image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil))
            }, icon: .secondaryLabelColor, tint: .systemBlue, underlineHeight: 2)
        let grid = Self.makeGrid(width: layout.scroll.width)
        let footer = ReactionPickerFooter(
            glyphFont: NSFont(name: "AppleColorEmoji", size: ReactionPickerFooter.glyphPointSize) ?? .systemFont(ofSize: ReactionPickerFooter.glyphPointSize),
            nameFont: .systemFont(ofSize: 13, weight: .semibold),
            shortcodeFont: .systemFont(ofSize: 12), nameInk: .labelColor, shortcodeInk: .secondaryLabelColor)
        let root = ReactionPickerGalleryCard(frame: bounds)

        // Act
        chrome.frame = bounds
        categories.frame = layout.categories
        categories.showActive(searching ? nil : "Smileys")
        search.frame = layout.search
        let results = ReactionEmojiGrid.Section(title: "Search Results", emoji: Self.nature.emoji)
        grid.show(searching ? [results] : [Self.smileys, Self.nature], previewsFirst: searching)
        grid.frame.origin = layout.scroll.origin
        footer.frame = layout.footer
        if searching {
            footer.show(.init(glyph: "🌳", name: "Deciduous Tree", shortcode: ":deciduous_tree:"))
        }
        [chrome, categories, search, grid, footer].forEach { root.addSubview($0) }
        let bitmap = try #require(ComponentGallery.bitmap(size: bounds.size, appearance: appearance) { _ in root })
        let selected = grid.selectedFrame

        // Assert
        try MessageGalleryPictures.save(bitmap, as: "reaction-picker-\(searching ? "search" : "browse")-\(appearance)")
        #expect(search.acceptsFirstMouse(for: nil))
        #expect(categories.frame.maxY < search.frame.minY && search.frame.maxY < grid.frame.minY)
        #expect(grid.frame.maxY < footer.frame.minY)
        if searching {
            #expect(selected?.minX == 28 && footer.content?.shortcode == ":deciduous_tree:")
            #expect(categories.indicatorFrame == nil)
        } else {
            #expect(selected == nil && footer.content == nil)
            #expect(categories.indicatorFrame?.height == 2)
        }
    }
}

/// The gallery uses the same top-down coordinates as the picker's card.
private final class ReactionPickerGalleryCard: NSView {
    /// Category, editor, grid and footer descend from the top.
    override var isFlipped: Bool { true }
}
