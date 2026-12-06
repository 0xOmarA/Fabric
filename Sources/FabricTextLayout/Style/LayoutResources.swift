internal import CoreText
internal import FabricRichText
internal import Foundation

/// The Core Text objects layouts share: fonts, made once per process in `Typeface`'s table (`FontTable`) and shared by
/// every thread and the views, and run attribute dictionaries and paragraph styles, created once per thread and reused
/// by every later layout on that thread.
///
/// Reuse is what makes the ES-B8 budget reachable. A new `CTFont` starts with empty glyph caches, and filling them
/// (`TFont::InitASCIIDataCache`) cost a quarter of a typical measurement: with fresh fonts per layout the median
/// was 129 µs against the 60 µs budget (a typeset alone took 39 µs with a fresh font and 15 µs with a reused one,
/// measured on this machine). Bridging a Swift attribute dictionary for every run cost another eighth.
///
/// One font table serves every thread, so a pool thread that lays out for the first time finds the fonts the others
/// made, and no font is made twice or by name. Each thread also remembers the fonts it was given, beside its attribute
/// dictionaries and paragraph styles (`CTFont`, `NSDictionary` and `CTParagraphStyle` are not `Sendable`), in its
/// thread dictionary: a lookup it answers never touches another thread or takes a lock. Every lookup reads the current
/// thread's table, so a caller that suspends between two lookups and resumes on another thread stays correct.
enum LayoutResources {
    /// Names the role a message view resolves when drawing the run.
    static let inkRoleAttribute = "app.fabric.textLayout.inkRole"

    /// The font for `key`: the one this thread was given before, else `Typeface`'s table's, a font the table made for
    /// this call counting as a font creation of the layout's metering.
    ///
    /// The first call in the process waits for `FontRegistryWarmUp`, so the process's first font request is never
    /// made by many threads at once.
    static func font(for key: FontKey) -> CTFont {
        FontRegistryWarmUp.ready
        let table = ThreadResourceTable.current
        if let given = table.fonts[key] {
            return given
        }
        let found = makeFont(key)
        table.fonts[key] = found.font
        if found.made {
            LayoutMetering.record(.fontCreation)
        }
        return found.font
    }

    /// The Core Text attribute dictionary of a run with `attributes` in `metrics`' appearance.
    static func attributes(for attributes: TextAttributes, metrics: StyleMetrics) -> NSDictionary {
        let key = AttributeKey(attributes: attributes, appearance: metrics.sheet.appearance)
        let table = ThreadResourceTable.current
        if let cached = table.attributes[key] {
            return cached
        }
        let created = makeAttributes(attributes, metrics: metrics)
        table.remember(created, for: key)
        return created
    }

    /// The paragraph style of a paragraph with `direction` and `tabStops`, its later tabs `tabInterval` apart (zero
    /// keeps Core Text's own interval).
    static func paragraphStyle(direction: TextDirection, tabStops: [TextTab], tabInterval: Double = 0) -> CTParagraphStyle {
        let key = ParagraphStyleKey(direction: direction, tabStops: tabStops, tabInterval: tabInterval)
        let table = ThreadResourceTable.current
        if let cached = table.paragraphStyles[key] {
            return cached
        }
        let created = CoreTextBridge.paragraphStyle(direction: direction, tabStops: tabStops, tabInterval: tabInterval)
        table.remember(created, for: key)
        return created
    }

    /// The font of `key` from `Typeface`'s table, and whether the table made it for this call: Lato in the key's weight
    /// and slant, Roboto Mono or Apple Color Emoji, at the key's size. Roboto Mono has one weight and no italic, so code keeps its
    /// face whatever the formatting around it.
    private static func makeFont(_ key: FontKey) -> (font: CTFont, made: Bool) {
        let size = CGFloat(key.size)
        switch key.family {
        case .text:
            let weight: LatoWeight = switch key.weight {
            case .regular: .regular
            case .semibold: .semibold
            case .bold: .bold
            case .black: .black
            }
            return Typeface.latoFont(weight: weight, slant: key.slant == .italic ? .italic : .upright, size: size)
        case .monospace:
            return Typeface.monospacedFont(size: size)
        case .emoji:
            return Typeface.emojiFont(size: size)
        }
    }

    /// Creates the attribute dictionary of a run: its font, its colour (or the context's), its underline, its
    /// baseline shift and the run delegate of an inline object.
    ///
    /// Every run draws in the context's fill (`kCTForegroundColorFromContextAttributeName`, which wins over a colour
    /// attribute), so Core Text never sets a fill of its own while drawing a line: a link's blue set mid-line would
    /// stay the context's fill and colour the words after it. A run with a colour of its own still names it in
    /// `kCTForegroundColorAttributeName`, and the drawer sets the fill to it for that run's part of the line
    /// (`PreparedLine.inkSegments`); its underline takes the same fill.
    private static func makeAttributes(_ attributes: TextAttributes, metrics: StyleMetrics) -> NSDictionary {
        let dictionary = NSMutableDictionary()
        let font = font(for: attributes.font)
        dictionary[kCTFontAttributeName] = font
        dictionary[kCTForegroundColorFromContextAttributeName] = true
        if let advance = attributes.emojiAdvance {
            dictionary[kCTKernAttributeName] = advance - emojiAdvance(in: font)
        }
        let role: LineInkRole? = switch attributes.color {
        case .link: .link
        case .mention: .mention
        case .roomMention: .roomMention
        case .inlineCode: .inlineCode
        case .codeBlock: .codeBlock
        case .meta: .meta
        case .context, .declared: nil
        }
        if let role {
            dictionary[Self.inkRoleAttribute] = role.rawValue
        }
        switch ink(of: attributes.color, metrics: metrics) {
        case .context:
            break
        case .explicit(let color):
            dictionary[kCTForegroundColorAttributeName] = color
        }
        switch attributes.underline {
        case .none:
            break
        case .single:
            dictionary[kCTUnderlineStyleAttributeName] = CTUnderlineStyle.single.rawValue
        }
        switch attributes.baseline {
        case .none:
            break
        case .offset(let points):
            dictionary[kCTBaselineOffsetAttributeName] = points
        }
        switch attributes.content {
        case .glyphs:
            break
        case .object(let size):
            dictionary[kCTRunDelegateAttributeName] = CoreTextBridge.runDelegate(reserving: size)
        case .formula(let extent):
            dictionary[kCTRunDelegateAttributeName] = CoreTextBridge.runDelegate(
                width: extent.width, ascent: extent.ascent, descent: extent.descent)
        }
        return dictionary
    }

    /// The advance of an emoji in `font`, which an emoji among words is kerned from.
    private static func emojiAdvance(in font: CTFont) -> Double {
        let sample = NSAttributedString(string: "\u{1F600}", attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        return CoreTextBridge.metrics(of: CTLineCreateWithAttributedString(sample as CFAttributedString)).width
    }

    /// The colour `color` draws in: the context's fill colour, the appearance's link colour or a sender's colour.
    /// Text runs and a formula's rules and strokes share it, so a formula is one colour.
    static func ink(of color: TextColor, metrics: StyleMetrics) -> MathsInk {
        switch color {
        case .context, .roomMention, .meta:
            .context
        case .link:
            .explicit(metrics.linkColor)
        case .mention:
            .explicit(metrics.mentionColor)
        case .inlineCode(let ink), .codeBlock(let ink):
            .explicit(StyleMetrics.color(ink))
        case .declared(let color):
            .explicit(CGColor(srgbRed: Double(color.red) / 255, green: Double(color.green) / 255, blue: Double(color.blue) / 255, alpha: 1))
        }
    }
}

/// One thread's shared layout objects, kept in that thread's dictionary for the thread's lifetime.
///
/// Fonts are few (families × traits × the sizes a sheet derives), so they are kept for good. Attribute
/// dictionaries and paragraph styles also vary with sender colours, image sizes and table widths, so each of
/// those tables is emptied when it reaches `limit` entries, which bounds a thread's memory whatever the content.
private final class ThreadResourceTable {
    /// The thread-dictionary key of the table.
    private static let key = "app.fabric.textlayout.resources"
    /// The most entries an attribute or paragraph-style table holds before it is emptied.
    private static let limit = 512

    /// Fonts this thread was given by `Typeface`'s table.
    var fonts: [FontKey: CTFont] = [:]
    /// Attribute dictionaries created on this thread.
    private(set) var attributes: [AttributeKey: NSDictionary] = [:]
    /// Paragraph styles created on this thread.
    private(set) var paragraphStyles: [ParagraphStyleKey: CTParagraphStyle] = [:]

    /// The calling thread's table, created on its first layout.
    static var current: ThreadResourceTable {
        let dictionary = Thread.current.threadDictionary
        if let table = dictionary[key] as? ThreadResourceTable {
            return table
        }
        let table = ThreadResourceTable()
        dictionary[key] = table
        return table
    }

    /// Keeps an attribute dictionary.
    func remember(_ dictionary: NSDictionary, for key: AttributeKey) {
        if attributes.count >= Self.limit {
            attributes.removeAll(keepingCapacity: true)
        }
        attributes[key] = dictionary
    }

    /// Keeps a paragraph style.
    func remember(_ style: CTParagraphStyle, for key: ParagraphStyleKey) {
        if paragraphStyles.count >= Self.limit {
            paragraphStyles.removeAll(keepingCapacity: true)
        }
        paragraphStyles[key] = style
    }
}

/// What a run attribute dictionary is made from.
private struct AttributeKey: Hashable {
    /// The run's attributes.
    let attributes: TextAttributes
    /// The appearance, which decides the link colour.
    let appearance: Appearance
}

/// What a paragraph style is made from.
private struct ParagraphStyleKey: Hashable {
    /// The base writing direction.
    let direction: TextDirection
    /// Tab stops.
    let tabStops: [TextTab]
    /// The interval of the tabs after them.
    let tabInterval: Double
}

/// Everything that selects a font: family, weight, slant and size.
struct FontKey: Hashable {
    /// The typeface family.
    let family: FontFamily
    /// The weight of the requested face.
    let weight: FontWeight
    /// Upright or italic.
    let slant: FontSlant
    /// Size in points.
    let size: Double
}

/// The typeface families a layout uses.
enum FontFamily: Hashable {
    /// Lato (`Typeface`), for body text.
    case text
    /// Roboto Mono, for code and the source of a formula the typesetter cannot set.
    case monospace
    /// Apple Color Emoji, for emoji-only messages and emoji among words.
    case emoji
}

/// Font weight.
enum FontWeight: Hashable {
    /// Regular.
    case regular
    /// Search matches.
    case semibold
    /// Bold, for `b`, `strong`, small headings and table headers.
    case bold
    /// Black, for Slack's big and medium headings.
    case black
}

/// Font slant.
enum FontSlant: Hashable {
    /// Upright.
    case upright
    /// Italic, for `i`, `em` and table captions.
    case italic
}
