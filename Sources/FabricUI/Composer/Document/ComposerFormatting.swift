internal import AppKit
package import FabricRichText

/// The inline formatting of a run of composer text: the character styles and the link it carries (ES 1.8.6).
///
/// The composer's text storage is the document (DESKTOP-06), so formatting lives in the standard attributes the
/// text system itself edits: font traits for bold and italic (the Format menu's ⌘B and ⌘I are the text system's
/// own `addFontTrait:`), `underlineStyle`, `strikethroughStyle`, `superscript`, `link`, plus marks for inline code
/// and addresses that follow the typed text. This value is what the serializer reads from a run and writes back, so a run
/// formatted by a Markdown shortcut, by the Format menu or by a paste serialises the same way.
nonisolated package struct InlineFormat: Sendable, Hashable {
    /// The character styles.
    package var styles: Set<InlineStyle>
    /// The link the run belongs to, when it is part of one.
    package var link: LinkURL? {
        didSet { followsAddress = false }
    }
    /// A bare address is derived from the characters, including while a correction temporarily makes it invalid.
    var followsAddress = false

    mutating func setLink(_ url: LinkURL?, showing words: String) {
        link = url
        guard let url, words == url.rawValue || url.scheme == .mailto && "mailto:" + words == url.rawValue else { return }
        followsAddress = ComposerTypingRules.typedAddress(endingIn: words)?.url == url
    }

    /// Unformatted text.
    package static let plain = InlineFormat(styles: [], link: nil)

    /// A format of `styles` inside `link`.
    package init(styles: Set<InlineStyle>, link: LinkURL?) {
        self.styles = styles
        self.link = link
    }

    /// Whether Markdown shortcuts treat the run as opaque: code spans and links are never rescanned (ES 1.7.7).
    var isOpaque: Bool {
        styles.contains(.code) || link != nil
    }
}

/// The composer's attribute keys of its own.
extension NSAttributedString.Key {
    /// The block a paragraph belongs to, a `ComposerBlockMarker`; a plain paragraph has none. It covers the
    /// paragraph's characters and its terminating newline, as paragraph attributes do in the text system.
    nonisolated static let composerBlock = NSAttributedString.Key("app.fabric.composer.block")
    /// Inline styles temporarily hidden by code, for toggling it back off.
    nonisolated static let composerBeforeCode = NSAttributedString.Key("app.fabric.composer.beforeCode")
    /// Keeps the distinction between a named link and an address through native editing and undo.
    nonisolated static let composerAddress = NSAttributedString.Key("app.fabric.composer.address")
    /// Marks inline code with `true`; the run is also drawn in the monospaced font.
    nonisolated static let composerInlineCode = NSAttributedString.Key("app.fabric.composer.inlineCode")
}

/// A paragraph's block and its list or quote nesting: 0 for an item of a top-level list, 1 for an item
/// of a list inside an item, and so on up to `maximumDepth`. Other blocks have depth 0. The sent format carries
/// nested lists (HTML `ul` and `ol` inside `li`, the body's indented markers), so Tab and Shift-Tab nest an item.
/// A list item or code line can also sit inside a quote (`quoted`), as Slack keeps lists and code in a quote.
nonisolated struct ComposerParagraph: Sendable, Hashable {
    /// The deepest list item: five levels, the deepest Slack's box has been seen to take.
    static let maximumDepth = 4

    let block: ComposerBlock
    /// List or quote nesting, starting at zero.
    let depth: Int
    /// Whether a list item or code line sits inside a quote; always false for other blocks.
    let quoted: Bool
    /// A `>` explicitly entered on this line, which makes an empty line part of the quote.
    let keepsEmptyQuoteLine: Bool

    /// A paragraph of `block` at `depth` (bounded for lists and quotes), inside a quote when `quoted` and the block is a
    /// list item or code.
    init(_ block: ComposerBlock, depth: Int = 0, quoted: Bool = false, keepsEmptyQuoteLine: Bool = false) {
        self.block = block
        self.depth = block.isListItem || block == .quote ? min(max(depth, 0), Self.maximumDepth) : 0
        self.quoted = quoted && block.canSitInQuote
        self.keepsEmptyQuoteLine = keepsEmptyQuoteLine && block == .quote
    }

    /// The same block at `depth`.
    func at(depth: Int) -> ComposerParagraph {
        ComposerParagraph(block, depth: depth, quoted: quoted, keepsEmptyQuoteLine: keepsEmptyQuoteLine)
    }

    /// Whether the line is part of a quote: a quote line, or a list item or code line inside one.
    var isInQuote: Bool {
        block == .quote || quoted
    }

    /// How many quote bars stand beside the line.
    var quoteLevels: Int {
        block == .quote ? depth + 1 : quoted ? 1 : 0
    }

    /// What the line becomes when it leaves its list or code block: a quote line inside a quote, else plain.
    var outside: ComposerParagraph? {
        quoted ? ComposerParagraph(.quote) : nil
    }

    /// `block` in place of this paragraph's, inside the quote this one is in.
    func becoming(_ block: ComposerBlock, depth: Int = 0) -> ComposerParagraph {
        ComposerParagraph(block, depth: depth, quoted: isInQuote)
    }
}

/// What kind of block a block is, whatever its list start or language.
extension ComposerBlock {
    /// Whether it is a list item, bulleted or numbered.
    nonisolated var isListItem: Bool {
        switch self {
        case .bulletedItem, .numberedItem: true
        case .quote, .codeBlock, .heading, .divider: false
        }
    }

    /// Whether it can sit inside a quote and keep its kind: a list item or code.
    nonisolated var canSitInQuote: Bool {
        switch self {
        case .bulletedItem, .numberedItem, .codeBlock: true
        case .quote, .heading, .divider: false
        }
    }

    /// Whether `other` is a block of the same kind.
    nonisolated func isSameKind(as other: ComposerBlock) -> Bool {
        switch (self, other) {
        case (.bulletedItem, .bulletedItem), (.numberedItem, .numberedItem), (.quote, .quote), (.codeBlock, .codeBlock), (.heading, .heading),
            (.divider, .divider): true
        case (.bulletedItem, _), (.numberedItem, _), (.quote, _), (.codeBlock, _), (.heading, _), (.divider, _): false
        }
    }
}

/// The block attribute's value: an object, because attribute values are compared with `isEqual(_:)` when the text
/// system coalesces runs, so two markers of the same paragraph kind must compare equal.
nonisolated final class ComposerBlockMarker: NSObject {
    /// The paragraph's block and depth.
    let paragraph: ComposerParagraph

    init(_ paragraph: ComposerParagraph) {
        self.paragraph = paragraph
    }

    /// Equal when the paragraphs are equal.
    override func isEqual(_ object: Any?) -> Bool {
        (object as? ComposerBlockMarker)?.paragraph == paragraph
    }

    /// The paragraph's hash.
    override var hash: Int {
        paragraph.hashValue
    }
}

/// Reading and writing inline formats as text attributes.
extension InlineFormat {
    /// The format the attributes of a run express.
    init(attributes: [NSAttributedString.Key: Any]) {
        var styles: Set<InlineStyle> = []
        if let font = attributes[.font] as? NSFont {
            let traits = font.fontDescriptor.symbolicTraits
            // A heading's face is heavy by itself; Bold is not offered inside one.
            let block = (attributes[.composerBlock] as? ComposerBlockMarker)?.paragraph.block
            if traits.contains(.bold), !block.isHeading { styles.insert(.bold) }
            if traits.contains(.italic) { styles.insert(.italic) }
        }
        if Self.isSet(attributes[.underlineStyle]) { styles.insert(.underline) }
        if Self.isSet(attributes[.strikethroughStyle]) { styles.insert(.strikethrough) }
        if (attributes[.composerInlineCode] as? Bool) == true { styles.insert(.code) }
        if let shift = attributes[.superscript] as? NSNumber {
            if shift.intValue > 0 { styles.insert(.superscript) }
            if shift.intValue < 0 { styles.insert(.subscript) }
        }
        self.init(styles: styles, link: Self.link(attributes[.link]))
        followsAddress = attributes[.composerAddress] as? Bool == true
    }

    /// Whether a numeric line-style attribute is present and not `none`.
    private static func isSet(_ value: Any?) -> Bool {
        ((value as? NSNumber)?.intValue ?? 0) != 0
    }

    /// The link of a `link` attribute, when it holds a URL with an allowlisted scheme.
    private static func link(_ value: Any?) -> LinkURL? {
        let text: String? =
            switch value {
            case let url as URL: url.absoluteString
            case let string as String: string
            default: nil
            }
        return text.flatMap { try? LinkURL($0) }
    }
}

/// Whether a paragraph's block is a heading.
extension Optional where Wrapped == ComposerBlock {
    /// True for a heading of any level.
    var isHeading: Bool {
        if case .heading = self { return true }
        return false
    }
}
