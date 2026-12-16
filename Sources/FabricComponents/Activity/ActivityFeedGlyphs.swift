import AppKit

/// The Activity page's glyphs, Slack's own outlines at the sizes Slack draws them.
enum ActivityFeedGlyphs {
    /// The Detailed layout's glyph (Slack's `table`).
    static func detailed() -> NSImage { IconOutline.table.image(side: 18) }
    /// The Dense layout's glyph (Slack's `menu`).
    static func dense() -> NSImage { IconOutline.menu.image(side: 18) }
    /// The header's settings (Slack's `ellipsis-vertical-filled`).
    static func settings() -> NSImage { IconOutline.ellipsisVertical.image(side: 20) }
    /// The add-tab plus (Slack's `plus-filled`).
    static func addTab() -> NSImage { IconOutline.plusFilled.image(side: 16) }
    /// A chevron down (Slack's `caret-down`).
    static func caret() -> NSImage { IconOutline.caretDown.image(side: 16) }
    /// Unreads and Mark as unread (Slack's `mark-as-unread`).
    static func unreads(side: CGFloat = 16) -> NSImage { IconOutline.markAsUnread.image(side: side) }
    /// Filters (Slack's `refine`).
    static func filters() -> NSImage { IconOutline.refine.image(side: 16) }
    /// Search (Slack's `search`).
    static func search() -> NSImage { IconOutline.search.image(side: 20) }
    /// Clear (Slack's `eraser`).
    static func clear(side: CGFloat = 18) -> NSImage { IconOutline.eraser.image(side: side) }
    /// The tab glyphs (Slack's `direct-messages`, `mentions` and `threads`).
    static func directMessages() -> NSImage { IconOutline.directMessages.image(side: 16) }
    static func mentions() -> NSImage { IconOutline.mentions.image(side: 16) }
    static func threads() -> NSImage { IconOutline.threads.image(side: 16) }
    /// Mark selected as read (Slack's square with a tick).
    static func markRead(side: CGFloat = 16) -> NSImage { IconOutline.markSelectedRead.image(side: side) }
}
