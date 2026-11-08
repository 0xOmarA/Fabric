internal import CoreGraphics
internal import FabricRichText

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
    var lineHeight: Double { (base * 22 / 15 * 2).rounded() / 2 }

    /// The size of a heading: larger for higher levels, `h5` at body size and `h6` slightly smaller.
    func headingSize(_ level: HeadingLevel) -> Double {
        let scale: Double =
            switch level {
            case .one: 1.6
            case .two: 1.4
            case .three: 1.25
            case .four: 1.1
            case .five: 1.0
            case .six: 0.9
            }
        return base * scale
    }

    /// The size of an emoji-only message, which renders large with the system emoji font (ES 1.7.5).
    var largeEmojiSize: Double { base * 2.5 }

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

    /// The colour baked into link text: the system link colour of the appearance.
    var linkColor: CGColor {
        switch sheet.appearance {
        case .light: CGColor(srgbRed: 0, green: 0x68 / 255, blue: 0xDA / 255, alpha: 1)
        case .dark: CGColor(srgbRed: 0x41 / 255, green: 0x9C / 255, blue: 1, alpha: 1)
        }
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
