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
    /// The canvas of an action drawn from Slack's own glyph paths.
    package static let slackGlyph: CGFloat = 18
    /// The height of the recent-reactions separator.
    static let separatorHeight: CGFloat = 16
    /// Gap on each side of the separator.
    static let separatorSpace: CGFloat = 4
    /// The edge and separator stroke.
    static let stroke: CGFloat = 1
    /// The glass corner radius: Slack's `--sk6-radius-xlarge` on `c-message_actions__group`, measured on the reference
    /// Slack (2026-12-05). The cells are icon buttons (`IconButtonShape.messageAction`).
    static let radius: CGFloat = 12
}
