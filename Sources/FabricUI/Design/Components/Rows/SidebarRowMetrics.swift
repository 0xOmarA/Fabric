package import AppKit

/// The shipped sidebar row metrics in DESIGN.md §3.4.4, §3.5.5, §3.5.6 and C34.
nonisolated package enum SidebarRowMetrics {
    /// Decode at twice the portrait's point size to keep photos sharp.
    static let avatarScale: CGFloat = 2
    /// The mute glyph is a point smaller than the trailing glyphs.
    static let mutedGlyphReduction: CGFloat = 1
    /// The full-width divider between DM previews.
    static let dmSeparatorHeight: CGFloat = 1
    /// Focus stroke width inside the row fill (SM64).
    static let focusStrokeWidth = FabricMetric[.space2]
    /// Path inset so the outer edge sits two points inside the fill (SM64).
    static let focusStrokeInset = FabricMetric[.space2] + focusStrokeWidth / 2
    /// The radius of the focus path, inside the six-point outline (C34).
    static let focusStrokeRadius = FabricMetric[.space6] - focusStrokeWidth / 2
    /// The measured baseline correction for a run-in status suffix.
    static let suffixBaselineAdjustment: CGFloat = 0.5
    /// The gap between a muted room's text and its bell (sidebar/041).
    static let muteGap: CGFloat = 10
    /// Padding on either side of the cell's text.
    static let labelPadding = FabricMetric[.space2]
    /// Space for about six letters and an ellipsis beside the date at ordinary widths.
    static let standardNameFloor: CGFloat = 64
}
