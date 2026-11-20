internal import AppKit

/// The read-only member window's measured rows and the Details focus plate in DESIGN.md 3.13.18.
nonisolated enum MemberRowMetrics {
    /// Pitch of the read-only member window.
    static let summaryHeight: CGFloat = 32
    /// Side margins in the read-only member window.
    static let summaryInset = FabricMetric[.space12]
    /// Separation of the name and membership columns.
    static let summaryColumnGap = FabricMetric[.space4]
    /// The top of the read-only text boxes.
    static let summaryTextTop: CGFloat = 7
    /// The read-only text boxes' height.
    static let summaryTextHeight: CGFloat = 18
    /// The membership caption's trailing column.
    static let summaryDetailWidth: CGFloat = 72
    /// Inset of the Details plate from the two sides.
    static let detailsInset = FabricMetric[.space12]
    /// Inset of the Details plate from the top and bottom.
    static let detailsVerticalInset = FabricMetric[.space2]
    /// The Details plate's corner radius.
    static let detailsRadius = FabricMetric[.space8]
}
