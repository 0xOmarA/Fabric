import AppKit

/// The Activity page's glyphs, Slack's own outlines at the sizes Slack draws them.
enum ActivityFeedGlyphs {
    /// The Detailed layout's glyph (Slack's `table`).
    static func detailed() -> NSImage { SlackComposerGlyph.table.image(side: 18) }
    /// The Dense layout's glyph (Slack's `menu`).
    static func dense() -> NSImage { SlackComposerGlyph.menu.image(side: 18) }
    /// The header's settings (Slack's `ellipsis-vertical-filled`).
    static func settings() -> NSImage { SlackComposerGlyph.ellipsisVertical.image(side: 20) }
    /// The add-tab plus (Slack's `plus-filled`).
    static func addTab() -> NSImage { SlackComposerGlyph.plusFilled.image(side: 16) }
    /// A chevron down (Slack's `caret-down`).
    static func caret() -> NSImage { SlackComposerGlyph.caretDown.image(side: 16) }
    /// Unreads and Mark as unread (Slack's `mark-as-unread`).
    static func unreads(side: CGFloat = 16) -> NSImage { SlackComposerGlyph.markAsUnread.image(side: side) }
    /// Filters (Slack's `refine`).
    static func filters() -> NSImage { SlackComposerGlyph.refine.image(side: 16) }
    /// Search (Slack's `search`).
    static func search() -> NSImage { SlackComposerGlyph.search.image(side: 20) }
    /// Clear (Slack's `eraser`).
    static func clear(side: CGFloat = 18) -> NSImage { SlackComposerGlyph.eraser.image(side: side) }
    /// The hovered row's More actions (Slack's `ellipsis-vertical-filled`).
    static func more(side: CGFloat = 18) -> NSImage { SlackComposerGlyph.ellipsisVertical.image(side: side) }
    /// The tab glyphs (Slack's `direct-messages`, `mentions` and `threads`).
    static func directMessages() -> NSImage { SlackComposerGlyph.directMessages.image(side: 16) }
    static func mentions() -> NSImage { SlackComposerGlyph.mentions.image(side: 16) }
    static func threads() -> NSImage { SlackComposerGlyph.threads.image(side: 16) }
    /// Mark selected as read (Slack's square with a tick).
    static func markRead(side: CGFloat = 16) -> NSImage { SlackComposerGlyph.markSelectedRead.image(side: side) }
}
