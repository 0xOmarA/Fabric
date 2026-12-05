internal import AppKit

/// The measures of a page's header (`PageHeaderView`, DESIGN.md 3.4.3), Slack's view header with a title alone (its
/// Threads view, the reference Slack, 2026-12-05).
nonisolated enum PageHeaderMetrics {
    /// The header's height, its bottom line included: Slack's 49 px.
    static let height: CGFloat = 49
    /// The bottom line's thickness: Slack's 1 px inset shadow.
    static let lineThickness: CGFloat = 1
}
