internal import AppKit

/// The read-only member window's measured rows and the Details focus plate in DESIGN.md 3.13.18.
nonisolated enum MemberRowMetrics {
    /// Side margins in the read-only member window.
    static let summaryInset = FabricMetric[.space12]
    /// Separation of the name and membership columns.
    static let summaryColumnGap = FabricMetric[.space4]
    /// The Details plate fills the whole row edge to edge, square, as Slack's.
    static let detailsInset: CGFloat = 0
    /// The Details plate's top and bottom inset.
    static let detailsVerticalInset: CGFloat = 0
    /// The Details plate's corner radius.
    static let detailsRadius: CGFloat = 0
}
