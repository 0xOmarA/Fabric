package import Foundation

/// Suggestions panel geometry from DESIGN.md §3.6.8.2 and [C63].
nonisolated package enum SearchPanelMetrics {
    /// The initial width used to size the panel and its parts before layout.
    package static let minimumWidth: CGFloat = 560
    /// The preferred expanded width when the window has room.
    package static let preferredWidth: CGFloat = 720
    /// The horizontal inset around the editor.
    package static let fieldInset: CGFloat = 12
    /// Combined horizontal room reserved for both sides of the search editor.
    package static let fieldInsets = 2 * fieldInset
    /// The minimum clearance from the window sides.
    package static let windowInset: CGFloat = 8
    /// The least gap between the suggestions panel and the toolbar's back, forward and Help controls beside the field.
    package static let controlGap: CGFloat = 4
    /// The height of a text row.
    package static let rowHeight: CGFloat = 32
    /// The height of a message preview and its surrounding space.
    package static let messageRowHeight: CGFloat = 66
    /// The height of a section heading.
    package static let headerHeight: CGFloat = 24
    /// The height of the quick filters and their vertical padding.
    package static let chipRowHeight: CGFloat = 44
}
