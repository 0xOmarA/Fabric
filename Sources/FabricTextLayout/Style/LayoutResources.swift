internal import CoreText
internal import FabricRichText
internal import Foundation

/// The Core Text objects layouts share: fonts, run attribute dictionaries and paragraph styles, created once per
/// thread and reused by every later layout on that thread.
///
/// Reuse is what makes the ES-B8 budget reachable. A new `CTFont` starts with empty glyph caches, and filling them
/// (`TFont::InitASCIIDataCache`) cost a quarter of a typical measurement: with fresh fonts per layout the median
/// was 129 µs against the 60 µs budget (a typeset alone took 39 µs with a fresh font and 15 µs with a reused one,
/// measured on this machine). Bridging a Swift attribute dictionary for every run cost another eighth.
///
/// Apple documents fonts as safe to use from several threads at once, but `CTFont`, `NSDictionary` and
/// `CTParagraphStyle` are not `Sendable`, so instead of one shared table each thread keeps its own in its thread
/// dictionary: a lookup never touches another thread's table and needs no lock. Every lookup reads the current
/// thread's table, so a caller that suspends between two lookups and resumes on another thread stays correct.
enum LayoutResources {
    /// The font for `key`.
    ///
    /// The first call in the process waits for `FontRegistryWarmUp`, so the process's first font request is never
    /// made by many threads at once.
    static func font(for key: FontKey) -> CTFont {
        FontRegistryWarmUp.ready
        let table = ThreadResourceTable.current
        if let cached = table.fonts[key] {
            return cached
        }
        let created = makeFont(key)
        table.fonts[key] = created
        LayoutMetering.record(.fontCreation)
        return created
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

    /// The paragraph style of a paragraph with `direction` and `tabStops`.
    static func paragraphStyle(direction: TextDirection, tabStops: [Double]) -> CTParagraphStyle {
        let key = ParagraphStyleKey(direction: direction, tabStops: tabStops)
        let table = ThreadResourceTable.current
        if let cached = table.paragraphStyles[key] {
            return cached
        }
        let created = CoreTextBridge.paragraphStyle(direction: direction, tabStops: tabStops)
        table.remember(created, for: key)
        return created
    }

    /// Creates the font of `key`: the system UI font, the user's fixed-pitch font or Apple Color Emoji at the
    /// key's size, with bold and italic traits applied where the family has them.
    private static func makeFont(_ key: FontKey) -> CTFont {
        let size = CGFloat(key.size)
        let base: CTFont =
            switch key.family {
            case .text:
                CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName(".AppleSystemUIFont" as CFString, size, nil)
            case .monospace:
                CTFontCreateUIFontForLanguage(.userFixedPitch, size, nil) ?? CTFontCreateWithName("Menlo" as CFString, size, nil)
            case .emoji:
                CTFontCreateWithName("Apple Color Emoji" as CFString, size, nil)
            }
        let traits = key.symbolicTraits
        guard !traits.isEmpty else {
            return base
        }
        return CTFontCreateCopyWithSymbolicTraits(base, 0, nil, traits, traits) ?? base
    }

    /// Creates the attribute dictionary of a run: its font, its colour (or the context's), its underline, its
    /// baseline shift and the run delegate of an inline object.
    private static func makeAttributes(_ attributes: TextAttributes, metrics: StyleMetrics) -> NSDictionary {
        let dictionary = NSMutableDictionary()
        dictionary[kCTFontAttributeName] = font(for: attributes.font)
        switch ink(of: attributes.color, metrics: metrics) {
        case .context:
            dictionary[kCTForegroundColorFromContextAttributeName] = true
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

    /// The colour `color` draws in: the context's fill colour, the appearance's link colour or a sender's colour.
    /// Text runs and a formula's rules and strokes share it, so a formula is one colour.
    static func ink(of color: TextColor, metrics: StyleMetrics) -> MathsInk {
        switch color {
        case .context:
            .context
        case .link:
            .explicit(metrics.linkColor)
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

    /// Fonts created on this thread.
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
    /// Tab stop positions.
    let tabStops: [Double]
}

/// Everything that selects a font: family, weight, slant and size.
struct FontKey: Hashable {
    /// The typeface family.
    let family: FontFamily
    /// Regular or bold.
    let weight: FontWeight
    /// Upright or italic.
    let slant: FontSlant
    /// Size in points.
    let size: Double

    /// The Core Text traits the weight and slant ask for.
    var symbolicTraits: CTFontSymbolicTraits {
        let bold: CTFontSymbolicTraits =
            switch weight {
            case .regular: []
            case .bold: .traitBold
            }
        let italic: CTFontSymbolicTraits =
            switch slant {
            case .upright: []
            case .italic: .traitItalic
            }
        return bold.union(italic)
    }
}

/// The typeface families a layout uses.
enum FontFamily: Hashable {
    /// The system UI font, for body text.
    case text
    /// The user's fixed-pitch font, for code and the source of a formula the typesetter cannot set.
    case monospace
    /// Apple Color Emoji, for emoji-only messages.
    case emoji
}

/// Font weight.
enum FontWeight: Hashable {
    /// Regular.
    case regular
    /// Bold, for `b`, `strong`, headings and table headers.
    case bold
}

/// Font slant.
enum FontSlant: Hashable {
    /// Upright.
    case upright
    /// Italic, for `i`, `em` and table captions.
    case italic
}
