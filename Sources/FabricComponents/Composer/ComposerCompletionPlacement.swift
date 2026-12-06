package import AppKit

/// Where the autocomplete panel sits (DESIGN.md 3.11.9): its bottom edge 6 pt above the composer's glass, so it never
/// covers the composer, except the emoji list, which Slack opens just above the caret's line; its leading edge 12 pt
/// before the caret, kept inside the composer's width; Slack's widths, or 480 pt for commands, room for each command's
/// usage and description (C-424), never wider than the composer; up to
/// eight of Slack's 32 pt rows before it scrolls, edge to edge with no padding, so the chosen row's bar is full-bleed.
/// Without the composer's frame it hangs below the caret's line.
nonisolated package struct ComposerCompletionPlacement: Sendable, Equatable {
    /// The panel's initial height before results are available.
    package static let initialHeight: CGFloat = 200
    /// The title's measured type size.
    package static let titleSize: CGFloat = 15
    /// The supporting detail's type size.
    package static let detailSize: CGFloat = 13
    /// Places the left edge a little before the native caret.
    private static let caretInset: CGFloat = 12
    /// The panel's frame on screen, when the caret or the composer is known.
    package let frame: CGRect?

    /// The panel's width for people and conversations, Slack's visible menu, as wide as the command list.
    package static let width: CGFloat = commandWidth
    /// The panel's width for emoji, Slack's `:` list.
    package static let emojiWidth: CGFloat = 420
    /// The panel's width for commands, Slack's command menu.
    package static let commandWidth: CGFloat = 516
    /// A row's height, Slack's: `composer/030` (2x) measures 64 px a row, and `message-actions/060` 57.6 px at the 1.76x
    /// its 15 pt `:large_blue_circle:` (204 px) gives.
    package static let rowHeight = CompactListRowVariant.completion.height
    /// The list's height before it scrolls, Slack's: a little under seven rows, so the last shows it continues.
    package static let maximumListHeight: CGFloat = 220
    /// The panel's corner radius, Slack's.
    package static let radius: CGFloat = 6
    /// The space above the first row and below the last, Slack's, which scrolls with the rows.
    package static let padding: CGFloat = 8
    /// The panel's bottom edge above the composer's frame, which lies just outside its drawn edge: Slack's list sits on
    /// the edge.
    package static let gap: CGFloat = 0.5
    /// The panel's bottom edge above the text's first line while the formatting bar shows: Slack's list covers the bar.
    package static let textClearance: CGFloat = 4
    /// The encryption line under the list, `footer`'s text wrapped at the panel's width, its hairline included (C58);
    /// zero without one.
    package let footerHeight: CGFloat

    /// The panel's width for `commands`, `emoji` or people over a composer at `composer`.
    package static func panelWidth(commands: Bool, emoji: Bool = false, composer: CGRect?) -> CGFloat {
        let wanted = commands ? commandWidth : emoji ? emojiWidth : width
        return composer.map { min(wanted, $0.width) } ?? wanted
    }

    /// The placement for `rows` results under `sections` section labels (C-424) with the caret at `caret` over a
    /// composer at `composer` (screen coordinates, y up), ending with an encryption line `footerHeight` tall, measured at
    /// the panel's width. The list is never taller than Slack's; what does not fit scrolls. With `textTop`, the top of the
    /// text's first line while the formatting bar shows, the list ends just above the text, over the bar, as Slack's does.
    package init(
        caret: CGRect?, composer: CGRect?, textTop: CGFloat? = nil, rows: Int, sections: Int = 0, commands: Bool, emoji: Bool = false,
        footerHeight: CGFloat = 0
    ) {
        let panelWidth = Self.panelWidth(commands: commands, emoji: emoji, composer: composer)
        let wanted = commands ? Self.commandWidth : emoji ? Self.emojiWidth : Self.width
        self.footerHeight = footerHeight
        let row = commands ? CompactListRowVariant.command.height : Self.rowHeight
        let content = CGFloat(max(rows, 1)) * row + CGFloat(max(sections, 0)) * ComposerCompletionSectionHeader.height
        let height = min(content + 2 * Self.padding, Self.maximumListHeight) + footerHeight
        if let composer {
            let width = panelWidth
            let leading = (caret?.minX ?? composer.minX + Self.caretInset) - Self.caretInset
            let x = min(max(leading, composer.minX), composer.maxX - width)
            let bottom = textTop.map { $0 + Self.textClearance } ?? composer.maxY + Self.gap
            frame = CGRect(x: x, y: bottom, width: width, height: height)
        } else if let caret {
            frame = CGRect(x: caret.minX, y: caret.minY - height, width: wanted, height: height)
        } else {
            frame = nil
        }
    }
}
