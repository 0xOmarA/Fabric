internal import AppKit
internal import FabricComponents

/// The shipped sidebar row metrics in DESIGN.md §3.4.4, §3.5.5 and C34.
nonisolated enum SidebarRowMetrics {
    /// The mute glyph is a point smaller than the trailing glyphs.
    static let mutedGlyphReduction: CGFloat = 1
    /// The compact sidebar pill radius (C33, C34).
    static let compactPlateRadius = MetricToken.listPillRadius.numbers[0]
    /// The sidebar theme's spacing tokens for the shared fill and outline.
    static let plate = SidebarRowPlate.Metrics(
        compactInset: FabricMetric[.listRowInset], compactRadius: compactPlateRadius, sectionRadius: FabricMetric[.listSectionRadius],
        focusMargin: FabricMetric[.space2], focusWidth: FabricMetric[.space2])
    /// The measured baseline correction for a run-in status suffix.
    static let suffixBaselineAdjustment: CGFloat = 0.5
    /// Padding on either side of the cell's text.
    static let labelPadding = FabricMetric[.space2]
    /// The leading and trailing padding in a label's measured width.
    static let labelHorizontalInsets = 2 * labelPadding
    /// A swipe action's title (the owner's report 6 of 2026-11-22): 12 pt Bold, so two actions of equal width keep their
    /// whole words beside the start of the conversation's name in a sidebar of the standard width.
    static var swipeTitleFont: NSFont { FabricFont.font(size: 12, weight: .bold, design: .standard) }
    /// Space for about six letters and an ellipsis beside the date at ordinary widths.
    static let standardNameFloor: CGFloat = 64
    /// The name width the draft pencil never takes: below it the pencil goes before any other mark (C-241).
    static let draftNameFloor: CGFloat = 80
    /// The Add rooms row's tile, Slack's Add channels' 16 px icon box: the glyph column's width, square.
    static let addTile: CGFloat = 16
    /// The tile's corners, Slack's 4 px.
    static let addTileRadius: CGFloat = 4
    /// The narrowest the Add rooms row's menu card is, Slack's Add channels menu's 200 px.
    static let addMenuWidth: CGFloat = 200
}
