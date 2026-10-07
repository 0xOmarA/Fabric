internal import AppKit
package import FabricRichText

/// The inline formatting of a run of composer text: the character styles and the link it carries (ES 1.8.6).
///
/// The composer's text storage is the document (DESKTOP-06), so formatting lives in the standard attributes the
/// text system itself edits: font traits for bold and italic (the Format menu's ⌘B and ⌘I are the text system's
/// own `addFontTrait:`), `underlineStyle`, `strikethroughStyle`, `superscript`, `link`, plus one attribute of the
/// composer's own for inline code. This value is what the serializer reads from a run and writes back, so a run
/// formatted by a Markdown shortcut, by the Format menu or by a paste serialises the same way.
nonisolated package struct InlineFormat: Sendable, Hashable {
    /// The character styles.
    package var styles: Set<InlineStyle>
    /// The link the run belongs to, when it is part of one.
    package var link: LinkURL?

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
    /// Marks inline code with `true`; the run is also drawn in the monospaced font.
    nonisolated static let composerInlineCode = NSAttributedString.Key("app.fabric.composer.inlineCode")
}

/// The block attribute's value: an object, because attribute values are compared with `isEqual(_:)` when the text
/// system coalesces runs, so two markers of the same block must compare equal.
nonisolated final class ComposerBlockMarker: NSObject {
    /// The block.
    let block: ComposerBlock

    /// A marker of `block`.
    init(_ block: ComposerBlock) {
        self.block = block
    }

    /// Equal when the blocks are equal.
    override func isEqual(_ object: Any?) -> Bool {
        (object as? ComposerBlockMarker)?.block == block
    }

    /// The block's hash.
    override var hash: Int {
        block.hashValue
    }
}

/// Reading and writing inline formats as text attributes.
extension InlineFormat {
    /// The format the attributes of a run express.
    init(attributes: [NSAttributedString.Key: Any]) {
        var styles: Set<InlineStyle> = []
        if let font = attributes[.font] as? NSFont {
            let traits = font.fontDescriptor.symbolicTraits
            if traits.contains(.bold) { styles.insert(.bold) }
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
