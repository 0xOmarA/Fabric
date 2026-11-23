internal import AppKit

/// The read-only member window's measured rows and the Details focus plate in DESIGN.md 3.13.18.
nonisolated enum MemberRowMetrics {
    /// Side margins in the read-only member window.
    static let summaryInset = FabricMetric[.space12]
    /// Separation of the name and membership columns.
    static let summaryColumnGap = FabricMetric[.space4]
    /// Inset of the Details plate from the two sides.
    static let detailsInset = FabricMetric[.space12]
    /// Inset of the Details plate from the top and bottom.
    static let detailsVerticalInset = FabricMetric[.space2]
    /// The Details plate's corner radius.
    static let detailsRadius = FabricMetric[.space8]
}
