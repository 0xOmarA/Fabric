internal import AppKit
internal import FabricRichText

/// How the composer draws its document: the fonts and paragraph styles that make each format and block visible.
///
/// Formatting is applied visibly (ES 1.7.7, RENDER-03): bold and italic are font traits, code is the monospaced
/// font, a heading is larger but not bold (so a bold run inside a heading stays distinguishable), and list items,
/// quotes and code blocks are indented. The composer never inserts marker characters for blocks; the block lives in
/// the paragraph's `composerBlock` attribute, so the visible text is exactly what is sent.
package struct ComposerTypography {
    /// The body point size.
    package let pointSize: Double

    /// Typography at `pointSize` points.
    package init(pointSize: Double) {
        self.pointSize = pointSize
    }

    /// The system's body size.
    package static let standard = ComposerTypography(pointSize: NSFont.systemFontSize)

    /// The typing attributes of an empty composer: plain text in a plain paragraph.
    var plainAttributes: [NSAttributedString.Key: Any] {
        attributes(for: .plain, in: nil)
    }

    /// The attributes of text in `format` inside a paragraph of `block` (`nil` for a plain paragraph).
    func attributes(for format: InlineFormat, in block: ComposerBlock?) -> [NSAttributedString.Key: Any] {
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font(for: format, in: block),
            .foregroundColor: NSColor.textColor,
            .paragraphStyle: paragraphStyle(for: block),
        ]
        if let block {
            attributes[.composerBlock] = ComposerBlockMarker(block)
        }
        if format.styles.contains(.underline) { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if format.styles.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if format.styles.contains(.code) { attributes[.composerInlineCode] = true }
        if format.styles.contains(.superscript) { attributes[.superscript] = 1 }
        if format.styles.contains(.subscript) { attributes[.superscript] = -1 }
        if let link = format.link, let url = URL(string: link.rawValue) {
            attributes[.link] = url
        }
        return attributes
    }

    /// The font of `format` in `block`: monospaced for code, larger for headings, with bold and italic traits.
    func font(for format: InlineFormat, in block: ComposerBlock?) -> NSFont {
        let size = pointSize * Self.scale(of: block)
        let base: NSFont =
            switch block {
            case .codeBlock: .monospacedSystemFont(ofSize: size, weight: .regular)
            case .bulletedItem, .numberedItem, .quote, .heading, .none:
                format.styles.contains(.code) ? .monospacedSystemFont(ofSize: size, weight: .regular) : .systemFont(ofSize: size)
            }
        var traits: NSFontDescriptor.SymbolicTraits = []
        if format.styles.contains(.bold) { traits.insert(.bold) }
        if format.styles.contains(.italic) { traits.insert(.italic) }
        guard !traits.isEmpty else {
            return base
        }
        let descriptor = base.fontDescriptor.withSymbolicTraits(base.fontDescriptor.symbolicTraits.union(traits))
        return NSFont(descriptor: descriptor, size: size) ?? base
    }

    /// The paragraph style of a block: indentation for lists, quotes and code.
    func paragraphStyle(for block: ComposerBlock?) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        let indent: Double =
            switch block {
            case .bulletedItem, .numberedItem, .quote, .codeBlock: pointSize * 1.5
            case .heading, .none: 0
            }
        style.firstLineHeadIndent = indent
        style.headIndent = indent
        return style
    }

    /// How much larger than body text a block's text is.
    private static func scale(of block: ComposerBlock?) -> Double {
        switch block {
        case .heading(.one): 1.5
        case .heading(.two): 1.3
        case .heading: 1.15
        case .bulletedItem, .numberedItem, .quote, .codeBlock, .none: 1
        }
    }
}
