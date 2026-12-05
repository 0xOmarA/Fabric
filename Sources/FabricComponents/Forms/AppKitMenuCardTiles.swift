package import AppKit

/// Slack's Create menu card (`.p-ia4_create_menu`, measured on the reference Slack, 2026-12-05), the C65 card's look for
/// a menu of tiles: 360 pt wide with 12 pt corners; a 44 pt heading of Lato Black 15, 16 pt in; 56 pt rows, each with a
/// 40 pt round tile 16 pt in and 7 pt down (Slack's row content starts 1 pt above the row) holding the item's glyph at
/// its own size, the title in Lato Bold 15 and the item's line in Lato 13 under it, 68 pt in, and the key hint 16 pt
/// before the trailing edge; a row with no line has its title on the tile's middle. The words stand on Slack's
/// baselines, measured on 2x captures.
/// Separators are full-width 1 pt lines with no space round them, and nothing lies above the heading or below the last
/// row. A lit row takes a faint wash across the card and its tile's fill and glyph trade colours; a plain tile, a glyph
/// with no circle, fills in a circle of its own while lit.
@MainActor
package enum AppKitMenuCardTiles {
    /// The card's width.
    package static let width: CGFloat = 360
    /// The card's corner radius: Slack's `--sk6-radius-xlarge` on `.p-ia4_create_menu`.
    package static let cornerRadius: CGFloat = 12
    /// The heading's row.
    package static let headingHeight: CGFloat = 44
    /// A tile's row.
    package static let rowHeight: CGFloat = 56
    /// A separator: its 1 pt line alone.
    package static let separatorHeight: CGFloat = 1
    /// The tile's side.
    package static let tileSide: CGFloat = 40
    /// The tile's and the heading's leading inset.
    package static let leadingInset: CGFloat = 16
    /// The tile's inset from its row's top.
    package static let tileTop: CGFloat = 7
    /// Where the titles start: after the tile and Slack's 12 pt gap.
    package static let titleInset: CGFloat = 68
    /// The key hint's trailing inset.
    package static let trailingInset: CGFloat = 16
    /// The least space between a title or line and the hint after it.
    private static let hintGap: CGFloat = 8
    /// Where the heading's words start below the card's top: their baseline 27.5 pt down, as Slack's.
    private static let headingTop: CGFloat = 12.5
    /// Where a title's words start below its row's top, the line under it: the baseline 24 pt down, as Slack's.
    private static let titleTop: CGFloat = 9
    /// Where a title with no line under it starts: its baseline 33 pt down, as Slack's Invite people.
    private static let loneTitleTop: CGFloat = 18
    /// Where an item's line starts: its baseline 43 pt down, as Slack's.
    private static let lineTop: CGFloat = 30
    /// Where the key hint starts: its baseline 32 pt down, as Slack's ⌘N.
    private static let hintTop: CGFloat = 19
    /// How much of its colour a disabled row's tile keeps.
    private static let disabledShare: CGFloat = 0.5

    /// The colours of a row's tile.
    package struct Tile {
        /// The circle at rest; nil for a plain glyph, which shows no circle until its row is lit.
        package let fill: NSColor?
        /// The glyph at rest.
        package let glyph: NSColor
        /// The circle while the row is lit.
        package let litFill: NSColor
        /// The glyph while the row is lit.
        package let litGlyph: NSColor

        /// A tile in these colours.
        package init(fill: NSColor?, glyph: NSColor, litFill: NSColor, litGlyph: NSColor) {
            self.fill = fill
            self.glyph = glyph
            self.litFill = litFill
            self.litGlyph = litGlyph
        }
    }

    /// The type and ink of a card of tiles.
    package struct Look {
        /// The heading's font: Lato Black 15.
        package let headingFont: NSFont
        /// A title's font: Lato Bold 15.
        package let titleFont: NSFont
        /// An item line's and a key hint's font: Lato 13.
        package let lineFont: NSFont
        /// The heading's words.
        package let heading: NSColor
        /// Titles and item lines.
        package let text: NSColor
        /// Key hints, and the words of a disabled row.
        package let hint: NSColor
        /// The wash over a lit row.
        package let wash: NSColor

        /// Supplies the type and colours when the card is drawn.
        package init(headingFont: NSFont, titleFont: NSFont, lineFont: NSFont, heading: NSColor, text: NSColor, hint: NSColor, wash: NSColor) {
            self.headingFont = headingFont
            self.titleFont = titleFont
            self.lineFont = lineFont
            self.heading = heading
            self.text = text
            self.hint = hint
            self.wash = wash
        }
    }

    /// Draws a heading: its words 16 pt in, on Slack's baseline.
    static func drawHeading(_ title: String, in rect: NSRect, look: Look) {
        let height = ceil(look.headingFont.ascender - look.headingFont.descender) + 1
        let words = NSAttributedString(string: title, attributes: [.font: look.headingFont, .foregroundColor: look.heading, .paragraphStyle: truncating])
        words.draw(with: NSRect(x: leadingInset, y: rect.minY + headingTop, width: max(rect.width - 2 * leadingInset, 0), height: height),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    /// Draws an item's row: the wash while lit, the tile, the key hint, then the title and the item's line before it.
    static func drawRow(_ item: AppKitMenuCardSurface.Item, in rect: NSRect, look: Look) {
        let lit = item.isHighlighted && item.isEnabled
        if lit {
            look.wash.setFill()
            NSBezierPath(rect: rect).fill()
        }
        let share = item.isEnabled ? 1 : disabledShare
        let tile = NSRect(x: leadingInset, y: rect.minY + tileTop, width: tileSide, height: tileSide)
        if let colours = item.tile, let fill = lit ? colours.litFill : colours.fill {
            fill.withAlphaComponent(fill.alphaComponent * share).setFill()
            NSBezierPath(ovalIn: tile).fill()
        }
        if let image = item.image {
            let ink = item.tile.map { lit ? $0.litGlyph : $0.glyph } ?? look.text
            draw(image, centredIn: tile, tint: ink.withAlphaComponent(ink.alphaComponent * share))
        }
        var textRight = rect.maxX - trailingInset
        if let trailing = item.trailing {
            let hint = NSAttributedString(string: trailing, attributes: [.font: look.lineFont, .foregroundColor: look.hint])
            let size = hint.size()
            hint.draw(at: NSPoint(x: textRight - size.width, y: rect.minY + hintTop))
            textRight -= size.width + hintGap
        }
        let ink = item.isEnabled ? look.text : look.hint
        let width = max(textRight - titleInset, 0)
        let line = item.subtitle.flatMap { $0.isEmpty ? nil : $0 }
        let titleHeight = ceil(look.titleFont.ascender - look.titleFont.descender) + 1
        NSAttributedString(string: item.title, attributes: [.font: look.titleFont, .foregroundColor: ink, .paragraphStyle: truncating]).draw(
            with: NSRect(x: titleInset, y: rect.minY + (line == nil ? loneTitleTop : titleTop), width: width, height: titleHeight),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        if let line {
            let lineHeight = ceil(look.lineFont.ascender - look.lineFont.descender) + 1
            NSAttributedString(string: line, attributes: [.font: look.lineFont, .foregroundColor: ink, .paragraphStyle: truncating])
                .draw(with: NSRect(x: titleInset, y: rect.minY + lineTop, width: width, height: lineHeight), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    /// One line cut short with an ellipsis.
    private static var truncating: NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        return paragraph
    }

    /// Draws `image` at its own size centred in `slot`, a template image in `tint`.
    private static func draw(_ image: NSImage, centredIn slot: NSRect, tint: NSColor) {
        let size = image.size
        let frame = NSRect(x: slot.midX - size.width / 2, y: slot.midY - size.height / 2, width: size.width, height: size.height)
        guard image.isTemplate else {
            image.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            return
        }
        let tinted = NSImage(size: size, flipped: false) { @Sendable rect in
            image.draw(in: rect)
            tint.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}
