package import AppKit

/// Fits the emoji picker's tabs, search, list, footer and tone chooser as Slack's picker lays them out.
nonisolated package struct ComposerEmojiFrames {
    package static let size = CGSize(width: 361, height: 454)
    /// The card's corner radius.
    package static let radius: CGFloat = 6
    /// The tab strip's height.
    package static let stripHeight: CGFloat = 42
    package static let footerHeight: CGFloat = 60
    package static let pinnedHeadingHeight: CGFloat = 26
    package static let tabGlyph: CGFloat = 20
    /// A tab's size; tabs sit side by side from the strip's leading inset, leaving any spare width after the last.
    package static let tabSize = CGSize(width: 34.3, height: 38)
    /// The tab glyph's inset from its tab's top leading corner.
    package static let tabGlyphInset = CGPoint(x: 5.8, y: 4)
    /// The first tab's inset from the card's leading edge.
    package static let tabsLeading: CGFloat = 8
    package static let searchHeight: CGFloat = 36
    /// The search field's corner radius.
    package static let searchRadius: CGFloat = 8
    package static let searchTextSize: CGFloat = 15
    /// The halo's reach outside the search field's focus ring.
    package static let searchHalo: CGFloat = 4
    /// The footer preview's emoji size.
    package static let previewGlyphSize: CGFloat = 32
    /// Align the preview and the first column over the button that opened the picker.
    private static let previewCenter: CGFloat = 29
    /// The toggle's hand size.
    package static let toneGlyphSize: CGFloat = 22
    /// A choice's larger hand.
    package static let toneChoiceSize: CGFloat = 22
    /// The rounded box enclosing the tones.
    package static let chooserRadius: CGFloat = 8
    /// The section headings' and the grid's inset in the list.
    package static let cellsLeading: CGFloat = 15

    /// The fixed choices stay at the edge next to the message.
    package enum QuickEdge { case top, bottom }
    package let quick: CGRect?

    /// The tabs in their spoken order.
    package let tabs: [CGRect]
    /// The rule across the foot of the strip.
    package let tabRule: CGRect
    /// The underline under the shown tab.
    package let activeTab: CGRect
    package let searchBox: CGRect
    /// The editor inside the search box.
    package let search: CGRect
    /// The list's viewport.
    package let grid: CGRect
    /// The pinned heading over the list's top.
    package let stickyHeading: CGRect
    /// The pinned heading's words, in its own frame.
    package let stickyTitle: CGRect
    /// The message shown in place of the list when no emoji match.
    package let empty: CGRect
    /// The footer band.
    package let footer: CGRect
    /// The previewed emoji, in the footer.
    package let glyph: CGRect
    /// The previewed emoji's name, in the footer.
    package let name: CGRect
    /// The previewed emoji's shortcode, in the footer.
    package let shortcode: CGRect
    /// Skin Tone's toggle, in the footer.
    package let tone: CGRect
    /// The toggle's hand, in the footer.
    package let toneHand: CGRect
    /// The toggle's title, in the footer.
    package let toneTitle: CGRect
    /// The opened chooser above the toggle.
    package let chooser: CGRect
    /// The heading inside the opened chooser.
    package let chooserTitle: CGRect
    /// The tone buttons inside the chooser.
    package let toneChoices: [CGRect]

    /// The frames for `categories` tabs, `selected` underlined, and `tones` choices.
    package init(size: CGSize = Self.size, categories: Int, selected: Int, tones: Int, quickEdge: QuickEdge? = nil) {
        let width = size.width
        let height: CGFloat = 46
        quick = quickEdge.map { edge in CGRect(x: 0, y: edge == .top ? 0 : size.height - height, width: width, height: height) }
        let top: CGFloat = quickEdge == .top ? height : 0
        let tab = Self.tabSize
        let tabTop = top + Self.stripHeight - tab.height
        tabs = (0..<categories).map { CGRect(x: Self.tabsLeading + CGFloat($0) * tab.width, y: tabTop, width: tab.width, height: tab.height) }
        tabRule = CGRect(x: 0, y: top + Self.stripHeight - 1, width: width, height: 1)
        activeTab = CGRect(x: Self.tabsLeading + CGFloat(selected) * tab.width, y: top + Self.stripHeight - 2, width: tab.width, height: 2)
        searchBox = CGRect(x: 17.5, y: top + 56, width: width - 35, height: Self.searchHeight)
        search = CGRect(x: 10.5, y: 9.2, width: searchBox.width - 23, height: 20)
        let footerTop = size.height - Self.footerHeight - (quickEdge == .bottom ? height : 0)
        grid = CGRect(x: 0, y: top + 99, width: width, height: max(footerTop - top - 99, 0))
        stickyHeading = CGRect(x: 6, y: grid.minY, width: width - 24, height: Self.pinnedHeadingHeight)
        stickyTitle = CGRect(x: 12, y: 5, width: stickyHeading.width - 26, height: 16)
        empty = CGRect(x: Self.cellsLeading, y: grid.minY + 40, width: width - 2 * Self.cellsLeading, height: 18)
        footer = CGRect(x: 0, y: footerTop, width: width, height: Self.footerHeight)

        glyph = CGRect(x: Self.previewCenter - 18, y: 13.2, width: 36, height: 40)
        tone = CGRect(x: width - 116.33, y: 17.5, width: 97.33, height: 28)
        toneHand = CGRect(x: tone.minX + 1, y: 18.2, width: 24, height: 30)
        toneTitle = CGRect(x: tone.minX + 27, y: 23, width: 70, height: 17)
        name = CGRect(x: 55.2, y: 13.8, width: max(tone.minX - 63, 0), height: 18)
        shortcode = CGRect(x: 55.2, y: 29.5, width: max(tone.minX - 63, 0), height: 16)

        let choiceWidth: CGFloat = 34
        let chooserWidth = CGFloat(tones) * choiceWidth + 24
        let chooserHeight: CGFloat = 80
        chooser = CGRect(x: width - 14 - chooserWidth, y: footerTop - chooserHeight + 8, width: chooserWidth, height: chooserHeight)
        chooserTitle = CGRect(x: 12, y: 10, width: chooserWidth - 24, height: 16)
        toneChoices = (0..<tones).map { CGRect(x: 12 + CGFloat($0) * choiceWidth, y: 34, width: choiceWidth, height: 36) }
    }

    /// Keep the card directly above its control, clamped to the window (window points, y up).
    package static func placement(size: CGSize = Self.size, anchor: CGRect, in area: CGRect, margin: CGFloat = 8) -> CGRect {
        var x = anchor.midX - previewCenter
        var y = anchor.maxY + margin
        x = min(max(x, area.minX + margin), area.maxX - margin - size.width)
        y = max(min(y, area.maxY - margin - size.height), area.minY + margin)
        return CGRect(origin: CGPoint(x: x.rounded(), y: y.rounded()), size: size)
    }
}
