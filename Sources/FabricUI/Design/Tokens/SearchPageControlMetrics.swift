internal import QuartzCore

/// Results page control geometry from DESIGN.md §3.6.8.6 and C67.
nonisolated enum SearchPageControlMetrics {
    /// The empty and retry action's edge, inside its layer.
    static let outline: CGFloat = 1
    /// The space between the search empty hint and its action in DESIGN §3.6.8.6.
    static let emptyActionGap: CGFloat = 12
}
