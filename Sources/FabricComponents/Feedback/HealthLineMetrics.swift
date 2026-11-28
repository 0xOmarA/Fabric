package import AppKit

/// Sidebar and overflow health-row measurements from DESIGN C36.
nonisolated package enum HealthLineMetrics {
    /// The one-line pitch.
    static let height: CGFloat = 28
    /// The pitch of a line with a determinate track.
    static let progressHeight: CGFloat = 36
    /// The space below the final visible row.
    package static let footerBottom: CGFloat = 8
    /// The list pane height from which the footer shows two notices whole; below it the second becomes "N more…" (a
    /// 1280 × 800 window gives the list about 750 pt, where two three-line notices took 170 pt of it).
    package static let wholeNoticesListHeight: CGFloat = 820
    /// The centre of the glyph column between 16 and 34 pt.
    static let glyphCentre: CGFloat = 25
    /// The size of a symbol or native waiting spinner in the glyph column.
    package static let glyphSize: CGFloat = 13
    /// The start of the sentence and the stacked action.
    static let textLeading: CGFloat = 42
    /// The reserve at the end of the sentence or action.
    package static let trailing: CGFloat = 16
    /// The gap between the sentence and a trailing action.
    static let inlineGap: CGFloat = 8
    /// The padding above and below a wrapped group.
    static let wrappedInset: CGFloat = 7
    /// The gap between a wrapped sentence and the action underneath.
    static let stackedGap: CGFloat = 2
    /// The height of one line if its native cell cannot measure it.
    static let fallbackTextHeight: CGFloat = 16
    /// The text-cell padding included when measuring a line without actions.
    static let textCellPadding: CGFloat = 4
    /// The upper bound used to ask a native cell for its wrapped height.
    static let textMeasureHeight: CGFloat = 200
    /// The close control's hit area.
    static let dismissSide: CGFloat = 16
    /// The space between the close and the action.
    static let dismissGap: CGFloat = 4
    /// The gap from the sentence to the progress track.
    static let progressGap: CGFloat = 4
    /// The height of the progress track and fill.
    static let progressThickness: CGFloat = 4
    /// The native row's starting width before its host measures it.
    static let initialWidth: CGFloat = 260
    /// The corner radius of the track.
    static let progressRadius: CGFloat = 2
}
