package import Foundation

/// Suggestions panel geometry from DESIGN.md §3.6.8.2 and [C63].
nonisolated package enum SearchPanelMetrics {
    /// The initial width used to size the panel and its parts before layout.
    package static let minimumWidth: CGFloat = 560
    /// The preferred expanded width when the window has room.
    package static let preferredWidth: CGFloat = 640
    /// The horizontal inset around the editor.
    package static let fieldInset: CGFloat = 12
    /// Combined horizontal room reserved for both sides of the search editor.
    package static let fieldInsets = 2 * fieldInset
    /// The panel's top above the resting field's.
    package static let aboveField: CGFloat = 2
    /// How far the field drops into the panel's first row while the panel shows.
    package static let fieldDrop: CGFloat = 8
    /// The rows' leading and trailing inset.
    package static let rowInset: CGFloat = 16
    /// The rule above a heading that follows other rows, and the space round it.
    package static let headingRule = (above: CGFloat(7), below: CGFloat(8))
    /// The minimum clearance from the window sides.
    package static let windowInset: CGFloat = 8
    /// The least gap between the suggestions panel and the toolbar's back, forward and Help controls beside the field.
    package static let controlGap: CGFloat = 4
    /// The height of a text row.
    package static let rowHeight: CGFloat = 40
    /// The height of a message preview and its surrounding space.
    package static let messageRowHeight: CGFloat = 52
    /// The height of a section heading and the space under it.
    package static let headerHeight: CGFloat = 36
    /// The height of the quick filters and their vertical padding.
    package static let chipRowHeight: CGFloat = 44
}
