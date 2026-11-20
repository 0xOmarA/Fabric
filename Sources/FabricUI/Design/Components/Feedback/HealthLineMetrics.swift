internal import AppKit

/// Sidebar and overflow health-row measurements from DESIGN C36.
nonisolated enum HealthLineMetrics {
    /// The one-line pitch.
    static let height = FabricMetric[.healthLine]
    /// The pitch of a line with a determinate track.
    static let progressHeight = MetricToken.healthLine.numbers.last ?? height
    /// The space below the final visible row.
    static let footerBottom = FabricMetric[.healthLineBottom]
    /// The centre of the glyph column between 16 and 34 pt.
    static let glyphCentre: CGFloat = 25
    /// The size of a symbol or native waiting spinner in the glyph column.
    static let glyphSize: CGFloat = 13
    /// The start of the sentence and the stacked action.
    static let textLeading: CGFloat = 42
    /// The reserve at the end of the sentence or action.
    static let trailing = FabricMetric[.space16]
    /// The gap between the sentence and a trailing action.
    static let inlineGap = FabricMetric[.space8]
    /// The padding above and below a wrapped group.
    static let wrappedInset: CGFloat = 7
    /// The gap between a wrapped sentence and the action underneath.
    static let stackedGap = FabricMetric[.space2]
    /// The height of one line if its native cell cannot measure it.
    static let fallbackTextHeight = FabricMetric[.space16]
    /// The text-cell padding included when measuring a line without actions.
    static let textCellPadding = FabricMetric[.space4]
    /// The upper bound used to ask a native cell for its wrapped height.
    static let textMeasureHeight: CGFloat = 200
    /// The close control's hit area.
    static let dismissSide = FabricMetric[.space16]
    /// The space between the close and the action.
    static let dismissGap = FabricMetric[.space4]
    /// The gap from the sentence to the progress track.
    static let progressGap = FabricMetric[.space4]
    /// The height of the progress track and fill.
    static let progressThickness = FabricMetric[.space4]
}
