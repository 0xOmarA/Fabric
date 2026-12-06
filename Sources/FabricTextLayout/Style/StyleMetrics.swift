internal import CoreGraphics
internal import CoreText
internal import FabricRichText

/// The default rich-message sizes shared by the layout engine and the app's text roles (DESIGN C41).
package enum RichMessageTypography {
    /// Slack still shows a message of this many emoji, and no more, at display size.
    package static let largeEmojiLimit = 23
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

    /// The least height of a line of text: Slack's 1.5 times its body, rounded to the nearest half point.
    var lineHeight: Double { sheet.body?.lineHeight ?? (base * 1.5 * 2).rounded() / 2 }

    /// Slack's heading sizes in proportion to the chosen transcript scale: big 18, medium and small 15.
    func headingSize(_ level: HeadingLevel) -> Double {
        let standard: Double =
            switch level {
            case .one: 18
            case .two, .three: 15
            case .four, .five, .six: 14
            }
        return scaled(standard)
    }

    /// Slack's heading weights: black for big and medium, bold for small and below.
    func headingWeight(_ level: HeadingLevel) -> FontWeight {
        switch level {
        case .one, .two: .black
        case .three, .four, .five, .six: .bold
        }
    }

    /// The size of an emoji-only message's emoji, as large as Slack's display-size emoji images.
    var largeEmojiSize: Double { scaled(32) }

    /// The line of an emoji-only message: the emoji's own height, as Slack's.
    var largeEmojiLineHeight: Double { scaled(32) }

    /// The emoji face's size for an emoji among words, whose picture is as large as Slack's inline emoji images.
    var inlineEmojiSize: Double { scaled(20) }

    /// How far apart emoji among words stand, as Slack's inline emoji images do.
    var inlineEmojiAdvance: Double { scaled(22) }

    /// How far an emoji among words is lowered, so its picture is centred on the line as Slack's images are.
    var inlineEmojiDrop: Double { inlineEmojiSize * 0.925 - (bodyAscentInLine - (lineHeight - inlineEmojiAdvance) / 2) }

    /// How far an emoji among words reaches above its baseline once lowered, which the line's height takes.
    var inlineEmojiAscent: Double { bodyAscentInLine - (lineHeight - inlineEmojiAdvance) / 2 }

    /// How far an emoji among words reaches below its baseline once lowered.
    var inlineEmojiDescent: Double { inlineEmojiAdvance - inlineEmojiAscent }

    /// The distance between tab stops in text: eight of the body face's spaces, CSS's `tab-size` as Slack draws it.
    var tabInterval: Double {
        let font = Typeface.font(weight: .regular, slant: .upright, size: CGFloat(base))
        var space: UniChar = 0x20
        var glyph: CGGlyph = 0
        var advance = CGSize.zero
        guard unsafe CTFontGetGlyphsForCharacters(font, &space, &glyph, 1) else {
            return 8 * base / 4
        }
        _ = unsafe CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &advance, 1)
        return 8 * Double(advance.width)
    }

    /// The baseline's distance below the top of a body line.
    private var bodyAscentInLine: Double {
        let font = Typeface.font(weight: .regular, slant: .upright, size: CGFloat(base))
        let ascent = Double(CTFontGetAscent(font)), descent = Double(CTFontGetDescent(font))
        return (lineHeight - ascent - descent) / 2 + ascent
    }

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

    /// A code block's text size (`CodeType.blockPointSize(besideBody:)`).
    var codeSize: Double { CodeType.blockPointSize(besideBody: base) }

    /// A code block's line (`CodeType.blockLineHeight(besideBody:)`).
    var codeLineHeight: Double { CodeType.blockLineHeight(besideBody: base) }

    /// How far a code block's text sits inside its box's leading edge: Slack's padding inside its border.
    var codeInset: Double { (base * 8 / 15).rounded() + 1 }

    /// How far a code block's text wraps before its box's trailing edge, which leaves Slack's room for its copy button.
    var codeTrailingInset: Double { (base * 32 / 15).rounded() + 1 }

    /// The space inside a code block's box above its first line and below its last: Slack's padding inside its border.
    var codePadding: Double { (base * 8 / 15).rounded() + 1 }

    /// The indent each quote level adds: the bar and the gap after it, as Slack's quote padding.
    var quoteStep: Double { (base * 16 / 15).rounded() }

    /// The width of a quote bar: 4 pt at the standard size.
    var quoteBarWidth: Double { max(2, (base * 4 / 15).rounded()) }

    /// The indent each list level adds, Slack's list item margin; the marker sits in it and the item's text starts after it.
    var listStep: Double { (base * 28 / 15).rounded() }

    /// Where a bullet's centre stands before its item's text, as Slack's marker box centres it.
    var bulletCentre: Double { base * 17 / 15 }

    /// How far a bullet's centre stands above the baseline.
    var bulletRise: Double { base * 4.5 / 15 }

    /// A round bullet's diameter, and the side of a square one.
    func bulletSize(_ shape: ListBulletShape) -> Double {
        switch shape {
        case .disc, .circle: base * 6.5 / 15
        case .square: base * 7 / 15
        }
    }

    /// The stroke of a hollow bullet.
    var bulletStroke: Double { base * 1.25 / 15 }

    /// Where a number's end stands before its item's text, as Slack's ordered list markers end.
    var numberEnd: Double { base * 12 / 15 }

    /// The space between two paragraphs, Slack's paragraph break.
    var blockSpacing: Double { base * 8 / 15 }

    /// The space under a heading, Slack's heading margin.
    var headingBelow: Double { base * 4 / 15 }

    /// The space a quote or a code block keeps above and below itself, Slack's block margin.
    var blockMargin: Double { base * 4 / 15 }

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

    /// The bullet of a bulleted list item at `depth` (1 for a top-level list), cycling as Slack's do.
    func bullet(depth: Int) -> ListBulletShape {
        switch (max(depth, 1) - 1) % 3 {
        case 0: .disc
        case 1: .circle
        default: .square
        }
    }

    /// The marker of a numbered item at `depth`: numbers, then letters, then roman numerals, cycling as Slack's do.
    func number(_ value: Int, depth: Int) -> String {
        switch (max(depth, 1) - 1) % 3 {
        case 0: "\(value)."
        case 1: Self.letters(value) + "."
        default: Self.roman(value) + "."
        }
    }

    /// `value` as lower-case letters: a to z, then aa.
    private static func letters(_ value: Int) -> String {
        var value = max(value, 1)
        var result = ""
        while value > 0 {
            value -= 1
            result = String(UnicodeScalar(UInt8(97 + value % 26))) + result
            value /= 26
        }
        return result
    }

    /// `value` as lower-case roman numerals, or digits past what they write.
    private static func roman(_ value: Int) -> String {
        guard (1...3999).contains(value) else { return "\(value)" }
        let table: [(Int, String)] = [(1000, "m"), (900, "cm"), (500, "d"), (400, "cd"), (100, "c"), (90, "xc"), (50, "l"), (40, "xl"), (10, "x"), (9, "ix"), (5, "v"), (4, "iv"), (1, "i")]
        var rest = value
        return table.reduce(into: "") { result, entry in
            while rest >= entry.0 {
                result += entry.1
                rest -= entry.0
            }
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

/// The bullet a list item draws.
package enum ListBulletShape: Sendable, Hashable {
    /// A filled circle, the top level's.
    case disc
    /// A hollow circle, the second level's.
    case circle
    /// A filled square, the third level's.
    case square

    /// The character copying puts in the bullet's place.
    var text: String {
        switch self {
        case .disc: "\u{2022}"
        case .circle: "\u{25E6}"
        case .square: "\u{25AA}"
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
