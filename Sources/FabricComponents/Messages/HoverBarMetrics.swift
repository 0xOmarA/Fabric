package import AppKit

/// C51 action-strip geometry, also used when the host places the bar beside message text.
nonisolated package enum HoverBarMetrics {
    /// Full strip and compact overflow height.
    static let height: CGFloat = 40
    /// One action's hit area.
    static let cell: CGFloat = 32
    /// The size of the recent reaction glyph.
    package static let emoji: CGFloat = 16
    /// The size of other action glyphs.
    package static let symbol: CGFloat = 15
    /// The height of the recent-reactions separator.
    static let separatorHeight: CGFloat = 16
    /// Gap on each side of the separator.
    static let separatorSpace: CGFloat = 4
    /// The edge and separator stroke.
    static let stroke: CGFloat = 1
    /// The glass and hover face corner radius.
    static let radius: CGFloat = 6
    /// The hover face is inset inside the action target.
    static let hoverInset: CGFloat = 2
}
