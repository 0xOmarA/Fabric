internal import CoreGraphics
internal import FabricRichText

/// The default rich-message sizes shared by the layout engine and the app's text roles (DESIGN C41).
package enum RichMessageTypography {
    /// Large emoji sit on a dedicated text line when there are at most three.
    package static let largeEmojiLimit = 3
    /// The glyph point size and custom emote height at the standard transcript size.
    package static let largeEmojiPointSize = 28.0
    /// The exact line height at the standard transcript size.
    package static let largeEmojiLineHeight = 34.0
}

/// Every size, indent, spacing and baked colour a layout uses, derived from one `StyleSheet`.
///
/// Keeping the derivation in one place is what makes `StyleSheet.revision` a complete cache key: nothing else
/// feeds a number into the builder or the typesetter.
struct StyleMetrics {
    /// The sheet the metrics derive from.
    let sheet: StyleSheet

    /// Body text size.
    var base: Double { sheet.textSize.points }

    /// The least height of a line of text: Slack's 22 pt line for its 15 pt body, the same proportion at every text
    /// size, rounded to the nearest half point. Code keeps Monaco's own line height.
    var lineHeight: Double { sheet.body?.lineHeight ?? (base * 22 / 15 * 2).rounded() / 2 }

    /// The C41 heading sizes in proportion to the chosen transcript scale.
    func headingSize(_ level: HeadingLevel) -> Double {
        let standard: Double =
            switch level {
            case .one: 18
            case .two: 16
            case .three: 15
            case .four, .five, .six: 14
            }
        return scaled(standard)
    }

    /// The size of an emoji-only message, which renders large with the system emoji font (ES 1.7.5).
    var largeEmojiSize: Double { scaled(RichMessageTypography.largeEmojiPointSize) }

    /// The line shared by oversized Unicode emoji and custom emotes.
    var largeEmojiLineHeight: Double { scaled(RichMessageTypography.largeEmojiLineHeight) }

    /// A design value at the chosen size, rounded to the same half point as a transcript role.
    private func scaled(_ standard: Double) -> Double { (2 * standard * base / TextSize.standard.points).rounded() / 2 }

    /// The size of superscript and subscript text relative to the text around it.
    var scriptScale: Double { 0.75 }

    /// The smallest size nested superscripts and subscripts shrink to.
    var minimumScriptSize: Double { max(base * 0.4, 4) }

    /// The furthest nested superscripts and subscripts move from the baseline.
    var maximumScriptShift: Double { base }

    /// How far superscript text rises above the baseline.
    var superscriptOffset: Double { base * 0.35 }

    /// How far subscript text drops below the baseline.
    var subscriptOffset: Double { -base * 0.2 }

    /// A code block's text size: Slack's 12 pt beside its 15 pt body, in proportion at every text size.
    var codeSize: Double { base * 12 / 15 }

    /// A code block's line: Slack's 1.5 times its 12 pt code (`rich-content/008`), 18 pt beside a 15 pt body.
    var codeLineHeight: Double { (codeSize * 1.5 * 2).rounded() / 2 }

    /// How far a code block's text sits inside its box's edge on the leading and the trailing side: Slack's 8 pt padding
    /// (`rich-content/002`, `008`).
    var codeInset: Double { (base * 8 / 15).rounded() }

    /// The space inside a code block's box above its first line and below its last: Slack's 8 pt padding, which the
    /// block's paragraph takes as its own height, so the box never reaches into the text around it.
    var codePadding: Double { (base * 8 / 15).rounded() }

    /// The indent each quote level adds.
    var quoteStep: Double { base * 1.2 }

    /// The width of a quote bar.
    var quoteBarWidth: Double { max(2, base / 5) }

    /// The indent each list level adds; the marker sits in it and the item's text starts after it.
    var listStep: Double { base * 2 }

    /// The space before a paragraph that starts a new block.
    var blockSpacing: Double { base * 0.5 }

    /// The space before a paragraph that continues a block (the next list item or table row).
    var itemSpacing: Double { base * 0.2 }

    /// The vertical space a horizontal rule occupies.
    var ruleHeight: Double { base }

    /// The thickness of a horizontal rule.
    var ruleThickness: Double { 1 }

    /// The line height an inline image is measured against; custom emoji are drawn at most two of these tall.
    var inlineObjectLineHeight: Double { base * 1.2 }

    /// Where a strikethrough line is drawn above the baseline (about half the x-height).
    var strikethroughRise: Double { base * 0.3 }

    /// The thickness of a strikethrough line.
    var strikethroughThickness: Double { max(1, base / 13) }

    /// The colour baked into link text: the sheet's link ink, the `link` role's (#1264A3 light, #2BA5CE dark).
    var linkColor: CGColor {
        Self.color(sheet.inks.link)
    }

    /// The colour baked into the text of a pill naming a person, a room or a message: the sheet's mention ink, the
    /// `mentionOtherText` role's.
    var mentionColor: CGColor {
        Self.color(sheet.inks.mention)
    }

    /// `ink` as an opaque sRGB colour.
    static func color(_ ink: InkColour) -> CGColor {
        CGColor(srgbRed: ink.red, green: ink.green, blue: ink.blue, alpha: 1)
    }

    /// The bullet of a bulleted list item at `depth` (1 for a top-level list).
    func bullet(depth: Int) -> String {
        switch depth {
        case ...1: "\u{2022}"
        case 2: "\u{25E6}"
        default: "\u{25AA}"
        }
    }

    /// The marker before a `details` summary: a right-pointing triangle when collapsed, a down-pointing one when
    /// expanded.
    func disclosureMarker(_ state: DisclosureState) -> String {
        switch state {
        case .collapsed: "\u{25B8} "
        case .expanded: "\u{25BE} "
        }
    }
}

/// Whether a `details` block shows its body.
enum DisclosureState: Hashable {
    /// Only the summary.
    case collapsed
    /// The summary and the body.
    case expanded
}
