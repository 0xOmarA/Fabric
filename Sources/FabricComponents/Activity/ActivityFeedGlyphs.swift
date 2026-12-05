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
    /// Mark selected as read, a stand-in until Slack's square-with-check outline is captured.
    static func markRead(side: CGFloat = 16) -> NSImage {
        let configuration = NSImage.SymbolConfiguration(pointSize: side - 4, weight: .regular)
        let inner = NSImage(systemSymbolName: "checkmark.square", accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        let image = NSImage(size: CGSize(width: side, height: side), flipped: false) { rect in
            guard let inner else { return true }
            let s = inner.size
            inner.draw(in: CGRect(x: (rect.width - s.width) / 2, y: (rect.height - s.height) / 2, width: s.width, height: s.height))
            return true
        }
        image.isTemplate = true
        return image
    }
}
