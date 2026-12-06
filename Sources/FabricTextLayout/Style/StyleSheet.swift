/// The user's text settings that fix how a document is laid out: the base text size and the appearance.
///
/// Every font, indent, spacing and baked colour of a layout derives from these two values (`StyleMetrics`), so a
/// layout result is fully determined by the document, the width and the sheet. The presentation layer builds one
/// sheet from the settings and passes it with every `LayoutRequest`; a settings change makes a new sheet whose
/// `revision` differs, which is what invalidates cached heights and prepared text (the layout key of ES 1.7.8).
///
/// ```swift
/// let sheet = StyleSheet(textSize: try TextSize(points: 15), appearance: .dark)
/// let request = LayoutRequest(document: document, width: width, style: sheet, names: names, details: .allCollapsed)
/// ```
package struct StyleSheet: Sendable, Hashable {
    /// The size of body text; headings, code and large emoji scale from it.
    package let textSize: TextSize
    /// The inline code point size at this body size.
    let inlineCodePointSize: Double
    /// Light or dark: decides the colours baked into the lines (links).
    package let appearance: Appearance
    /// The colours baked into link, mention and inline code text. The app passes the values of its design roles.
    package let inks: TextInks
    /// The body role's typography, when the caller supplies design tokens for it.
    let body: BodyTypography?

    /// A sheet with optional transcript inks, inline code size and body typography.
    package init(textSize: TextSize, appearance: Appearance, inks: TextInks? = nil, inlineCodePointSize: Double? = nil, body: BodyTypography? = nil) {
        self.textSize = textSize
        self.inlineCodePointSize = inlineCodePointSize ?? textSize.points
        self.appearance = appearance
        self.inks = inks ?? .standard(for: appearance)
        self.body = body
    }

    /// Keeps the document's other styles and uses `body` for its body text.
    package func withBody(_ body: BodyTypography) -> StyleSheet {
        StyleSheet(textSize: textSize, appearance: appearance, inks: inks, inlineCodePointSize: inlineCodePointSize, body: body)
    }

    /// The default: Slack's 15 pt text in the light appearance.
    package static let standard = StyleSheet(textSize: .standard, appearance: .light)

    /// The identity of everything in this sheet that changes a layout result, for cache keys.
    package var revision: StyleRevision {
        StyleRevision(textSize: textSize, inlineCodePointSize: inlineCodePointSize, appearance: appearance, inks: inks, body: body)
    }
}

/// The size, line height and slant supplied by a body role with the layout's regular text face.
package struct BodyTypography: Sendable, Hashable {
    /// Size in points after text scaling.
    let pointSize: Double
    /// Minimum line height in points after scaling, if the role specifies one.
    let lineHeight: Double?
    /// The role reads as an action in italic.
    let italic: Bool

    /// The metrics of the selected role.
    package init(pointSize: Double, lineHeight: Double?, italic: Bool = false) {
        self.pointSize = pointSize
        self.lineHeight = lineHeight
        self.italic = italic
    }
}

/// The colours a layout bakes into styled text, as sRGB components.
package struct TextInks: Sendable, Hashable {
    /// A link's text.
    package let link: InkColour
    /// The text of a pill naming a person, a room or a message.
    package let mention: InkColour
    /// The appearance's inline code ink, when supplied by the transcript.
    package let inlineCode: InkColour?
    /// The appearance's code block ink, when supplied by the transcript; the body's otherwise.
    package let codeBlock: InkColour?

    /// Inks from their colours.
    package init(link: InkColour, mention: InkColour, inlineCode: InkColour? = nil, codeBlock: InkColour? = nil) {
        self.link = link
        self.mention = mention
        self.inlineCode = inlineCode
        self.codeBlock = codeBlock
    }

    /// The colour roles' values for `appearance` (DESIGN.md 2.6.7, 2.6.9): `link` #1264A3 and #2BA5CE, `mentionOtherText`
    /// #0F5C99 and #39AACA (Slack's, `messages/002`, `messages/004`).
    package static func standard(for appearance: Appearance) -> TextInks {
        switch appearance {
        case .light: TextInks(link: InkColour(hex: 0x1264A3), mention: InkColour(hex: 0x0F5C99))
        case .dark: TextInks(link: InkColour(hex: 0x2BA5CE), mention: InkColour(hex: 0x39AACA))
        }
    }
}

/// One opaque sRGB colour, components 0 to 1.
package struct InkColour: Sendable, Hashable {
    /// Red.
    package let red: Double
    /// Green.
    package let green: Double
    /// Blue.
    package let blue: Double

    /// A colour from components.
    package init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// A colour from `0xRRGGBB`.
    package init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// The identity of a style sheet's layout-relevant settings: equal revisions produce equal layouts of equal
/// documents at equal widths (the `style` part of the layout key, ES 1.7.8).
package struct StyleRevision: Sendable, Hashable {
    /// The sheet's text size.
    let textSize: TextSize
    /// The inline code point size.
    let inlineCodePointSize: Double
    /// The sheet's appearance.
    let appearance: Appearance
    /// The sheet's inks.
    let inks: TextInks
    /// The body role's typography.
    let body: BodyTypography?
}

/// The base text size in points, limited to what the settings offer.
///
/// The limits keep every derived size positive and every layout bounded: a 0 pt or 10,000 pt font would make
/// Core Text produce degenerate or enormous lines.
package struct TextSize: Sendable, Hashable, Comparable {
    /// The sizes the settings can choose.
    package static let range: ClosedRange<Double> = 9...40
    /// Slack's body size, Fabric's default (DESIGN.md 2.2 `messageBody`).
    package static let standard = TextSize(valid: 15)

    /// The size in points.
    package let points: Double

    /// Validates a size.
    package init(points: Double) throws(StyleSheetError) {
        guard points.isFinite, Self.range.contains(points) else {
            throw .textSizeOutOfRange(points)
        }
        self.points = points
    }

    /// Wraps a size known to be in range.
    private init(valid points: Double) {
        self.points = points
    }

    /// Orders by size.
    package static func < (lhs: TextSize, rhs: TextSize) -> Bool {
        lhs.points < rhs.points
    }
}

/// The system appearance a layout is prepared for.
package enum Appearance: Sendable, Hashable {
    /// Aqua.
    case light
    /// Dark Aqua.
    case dark
}

/// Why a style setting was refused.
package enum StyleSheetError: Error, Sendable, Equatable {
    /// A text size outside `TextSize.range`, or not a finite number.
    case textSizeOutOfRange(Double)
}
