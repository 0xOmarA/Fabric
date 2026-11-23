package import AppKit

/// Fits the emoji picker's search, preview, categories and native tone chooser (DESIGN C50).
nonisolated package struct ComposerEmojiFrames {
    /// Search and grid side clearance.
    package static let inset: CGFloat = 14
    /// The chooser's native search face.
    package static let searchHeight: CGFloat = 36
    /// Category symbol size.
    package static let categoryGlyph: CGFloat = 16
    /// Native search input and its prompt size.
    package static let searchTextSize: CGFloat = 15
    /// The footer's current preview glyph.
    package static let previewGlyphSize: CGFloat = 28
    /// The compact hand in the toggle.
    package static let toneGlyphSize: CGFloat = 16
    /// A choice's larger hand.
    package static let toneChoiceSize: CGFloat = 22
    /// Extra width around the toggle's picture and title.
    package static let toneButtonPadding: CGFloat = 8
    /// The rounded box enclosing the tones.
    package static let chooserRadius: CGFloat = 8

    /// The measured category tabs in their spoken order.
    package let tabs: [CGRect]
    /// The rule across the category strip.
    package let tabRule: CGRect
    /// The accent under the active category.
    package let activeTab: CGRect
    /// The entire search plate.
    package let searchBox: CGRect
    /// The native editor inside the search plate.
    package let search: CGRect
    /// The grid viewport.
    package let grid: CGRect
    /// The message shown in place of the grid when no emoji match.
    package let empty: CGRect
    /// The preview and tone toggle across the footer.
    package let footer: CGRect
    /// The glyph preview.
    package let glyph: CGRect
    /// The readable name of the previewed emoji.
    package let name: CGRect
    /// The emoji's shortcode.
    package let shortcode: CGRect
    /// The footer's tone toggle.
    package let tone: CGRect
    /// The opened panel above that toggle.
    package let chooser: CGRect
    /// The heading inside the opened panel.
    package let chooserTitle: CGRect
    /// The individual tone buttons inside that panel.
    package let toneChoices: [CGRect]

    /// Uses the same picker token for both the tab underline and the grid's scrolling viewport.
    package init(size: CGSize, stripHeight: CGFloat, footerHeight: CGFloat, underline: CGFloat, categories: Int, selected: Int, toneWidth: CGFloat, tones: Int) {
        let inset = Self.inset
        let edge = ComposerFieldMetrics.edge
        let width = size.width
        let interior = max(width - 2 * inset, 0)
        let tabWidth = interior / CGFloat(max(categories, 1))
        tabs = (0..<categories).map { CGRect(x: inset + CGFloat($0) * tabWidth, y: 0, width: tabWidth, height: stripHeight - underline) }
        tabRule = CGRect(x: 0, y: stripHeight - edge, width: width, height: edge)
        activeTab = CGRect(x: inset + CGFloat(selected) * tabWidth, y: stripHeight - underline, width: tabWidth, height: underline)
        searchBox = CGRect(x: inset, y: stripHeight + inset, width: interior, height: Self.searchHeight)
        search = CGRect(x: 12, y: (Self.searchHeight - 20) / 2, width: max(interior - 24, 0), height: 20)
        let gridTop = searchBox.maxY + 10
        let footerTop = size.height - footerHeight
        grid = CGRect(x: 0, y: gridTop, width: width, height: max(footerTop - gridTop, 0))
        empty = CGRect(x: inset, y: gridTop + 24, width: interior, height: 18)
        footer = CGRect(x: 0, y: footerTop, width: width, height: footerHeight)

        let centre = footerHeight / 2
        glyph = CGRect(x: inset, y: centre - 17, width: 36, height: 34)
        tone = CGRect(x: width - inset - toneWidth, y: centre - 14, width: toneWidth, height: 28)
        let textLeading = inset + 44
        let textWidth = max(tone.minX - 8 - textLeading, 0)
        name = CGRect(x: textLeading, y: centre - 19, width: textWidth, height: 20)
        shortcode = CGRect(x: textLeading, y: centre + 1, width: textWidth, height: 17)

        let choiceWidth: CGFloat = 34
        let chooserWidth = CGFloat(tones) * choiceWidth + 24
        let chooserHeight: CGFloat = 80
        chooser = CGRect(x: width - inset - chooserWidth, y: footerTop - chooserHeight + 8, width: chooserWidth, height: chooserHeight)
        chooserTitle = CGRect(x: 12, y: 10, width: chooserWidth - 24, height: 16)
        toneChoices = (0..<tones).map { CGRect(x: 12 + CGFloat($0) * choiceWidth, y: 34, width: choiceWidth, height: 36) }
    }
}
