internal import AppKit
package import FabricCore
package import FabricRichText
internal import FabricStrings
internal import FabricTextLayout

/// How the composer draws its document: the fonts and paragraph styles that make each format and block visible.
///
/// Formatting is applied visibly (ES 1.7.7, RENDER-03): bold and italic are font traits, code is the monospaced
/// font, a heading is set in Slack's heavy weights (Bold is off inside one, as in Slack), and list items,
/// quotes and code blocks are indented to leave room for what `ComposerBlockDecorations` draws there: the list's
/// bullets and numbers, the quote's bar, the code's box. The composer never inserts marker characters for blocks; the
/// block lives in the paragraph's `composerBlock` attribute, so the visible text is exactly what is sent.
package struct ComposerTypography {
    /// The body point size.
    package let pointSize: Double

    /// The writing account's own names, used only when drawing a message link.
    let linkedRoomName: @MainActor (RoomId) -> UserText?

    package init(pointSize: Double, linkedRoomName: @escaping @MainActor (RoomId) -> UserText? = { _ in nil }) {
        self.pointSize = pointSize
        self.linkedRoomName = linkedRoomName
    }

    /// The composer's text, 14 pt on 21 pt lines (DESIGN.md 3.11.3, `composerText`).
    package static let standard = ComposerTypography(pointSize: Double(FabricFont.font(.composerText).pointSize))

    /// The typing attributes of an empty composer: plain text in a plain paragraph.
    var plainAttributes: [NSAttributedString.Key: Any] {
        attributes(for: .plain, in: nil)
    }

    /// Makes a native text run with the editor's paragraph and span attributes.
    func text(_ value: String, format: InlineFormat = .plain, in paragraph: ComposerParagraph? = nil) -> NSAttributedString {
        NSAttributedString(string: value, attributes: attributes(for: format, in: paragraph))
    }

    /// Only abbreviate a complete, unmodified message address for a conversation we can identify.
    /// The attachment represents the address itself, even in a saved draft or a copy to another app.
    func messageChip(_ text: String) -> LinkChipAttachment? {
        guard text.hasPrefix("https://matrix.to/#/!"), let target = MentionTarget.fromLink(text),
              case .event(.id(let room), _, _) = target, target.matrixToURL == text,
              let name = linkedRoomName(room), let url = try? LinkURL(text) else { return nil }
        return LinkChipAttachment(url: url, label: L10n.messagePillName(conversation: name))
    }

    /// Makes an indivisible native attachment with the attributes of its surrounding text.
    func attachmentText(_ value: NSTextAttachment, in paragraph: ComposerParagraph?) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: NSAttributedString(attachment: value))
        let style = attributes(for: .plain, in: paragraph)
        result.addAttributes(style, range: NSRange(location: 0, length: result.length))
        if let pill = value as? PillAttachment, case .user(let user) = pill.target {
            result.addAttribute(.toolTip, value: user.rawValue, range: NSRange(location: 0, length: result.length))
        } else if let chip = value as? LinkChipAttachment {
            result.addAttribute(.toolTip, value: chip.url.shownAddress, range: NSRange(location: 0, length: result.length))
        }
        return result
    }

    /// The attributes of text in `format` inside `paragraph` (`nil` for a plain paragraph). Inline code and code blocks
    /// take the message list's code inks (DESIGN.md 2.6.9, C41), so the box shows code as the sent message will.
    func attributes(for format: InlineFormat, in paragraph: ComposerParagraph?) -> [NSAttributedString.Key: Any] {
        let block = paragraph?.block
        // Code blocks are sent as literal text, including when converted from styled prose.
        let original = format
        var format = original
        if case .codeBlock = block {
            format = .plain
        } else if format.styles.contains(.code) {
            // The inline code face has one weight and no italic.
            format.styles.subtract([.bold, .italic])
        }
        let font = font(for: format, in: block)
        let ink: ColourRole =
            switch block {
            case .codeBlock: .codeText
            case .bulletedItem, .numberedItem, .quote, .heading, .divider, .none: format.styles.contains(.code) ? .inlineCodeText : .composerText
            }
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: FabricColor.color(ink),
            .paragraphStyle: paragraphStyle(for: paragraph),
            // Slack's box joins no letters, though the sent message does.
            .ligature: 0,
        ]
        if original != format {
            attributes[.composerBeforeCode] = ComposerBeforeCode(original)
        }
        if let paragraph {
            attributes[.composerBlock] = ComposerBlockMarker(paragraph)
        }
        if format.styles.contains(.underline) { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if format.styles.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if format.styles.contains(.code) { attributes[.composerInlineCode] = true }
        if format.styles.contains(.superscript) { attributes[.superscript] = 1 }
        if format.styles.contains(.subscript) { attributes[.superscript] = -1 }
        if format.followsAddress { attributes[.composerAddress] = true }
        if let link = format.link, let url = URL(string: link.rawValue) {
            attributes[.link] = url
        }
        return attributes
    }

    /// The font of `format` in `block`: Roboto Mono for code, as the transcript draws it, Lato otherwise, larger for
    /// headings, bold and italic as the format asks (the monospaced face has one weight and no italic). Code takes the sizes the sent message draws it in, from the
    /// same definitions the transcript reads: a code block's `CodeType` size, inline code the inline code role's size
    /// beside this body, scaled with a heading as the transcript scales it.
    func font(for format: InlineFormat, in block: ComposerBlock?) -> NSFont {
        let weight: LatoWeight = switch block {
        case .heading(.one), .heading(.two): .black
        case .heading: .bold
        default: format.styles.contains(.bold) ? .bold : .regular
        }
        let slant: LatoSlant = format.styles.contains(.italic) ? .italic : .upright
        switch block {
        case .codeBlock:
            return FabricFont.font(size: CodeType.blockPointSize(besideBody: pointSize), weight: weight, design: .monospaced, slant: slant)
        case .bulletedItem, .numberedItem, .quote, .heading, .divider, .none:
            guard format.styles.contains(.code) else {
                return FabricFont.font(size: pointSize * Self.scale(of: block), weight: weight, design: .standard, slant: slant)
            }
            let size = StyleSheet.inlineCodePointSize(besideBody: pointSize) * Self.scale(of: block)
            return FabricFont.font(size: size, weight: weight, design: .monospaced, slant: slant)
        }
    }

    /// How far a list item at `depth` stands in from its list's first level, as Slack's box steps its levels.
    package func nestedListIndent(depth: Int) -> Double {
        guard depth > 0 else { return 0 }
        return (pointSize * Double(30 + 28 * (depth - 1)) / 15).rounded()
    }

    /// Where a top-level list's text starts, as Slack's box sets it.
    var listText: Double {
        (pointSize * 26 / 15).rounded()
    }

    /// The width of the box a list's marker is set in, before its item's text.
    var markerBox: Double {
        pointSize * 24 / 15
    }

    /// How far the marker's box ends before its item's text.
    var markerBoxEnd: Double {
        pointSize * 3 / 15
    }

    /// Where a code box inside a quote starts from the bar's leading edge, as Slack's box sets it, tighter than the
    /// quote's text.
    var quotedCodeBox: Double {
        quoteBarWidth + (pointSize * 6 / 15).rounded()
    }

    /// Where code inside a quote starts from the bar's leading edge, as Slack's box sets it.
    var quotedCodeText: Double {
        quoteStep + (pointSize * 4 / 15).rounded()
    }

    /// The margin Slack's box keeps above and below a quote and a quoted list.
    var quoteMargin: Double {
        (pointSize * 4 / 15).rounded()
    }

    /// Where a quoted list's first-level text starts from the bar's leading edge, as Slack's box sets it.
    var quotedListText: Double {
        (pointSize * 37 / 15).rounded()
    }

    /// The space Slack's box keeps above a code box, outside it.
    var codeMarginAbove: Double {
        (pointSize * 4 / 15).rounded()
    }

    /// The space Slack's box keeps below a code box, outside it.
    var codeMarginBelow: Double {
        (pointSize * 5 / 15).rounded()
    }

    /// How far a code box reaches above its first line and below its last, its border included, as Slack's box pads it.
    var codePadding: Double {
        (pointSize * 9 / 15).rounded()
    }

    /// How far a code box reaches below its last line, as Slack's box draws it: a little short of the room kept there.
    var codeBoxBelow: Double {
        (pointSize * 8 / 15).rounded()
    }

    /// How far a quote's text sits from its bar's leading edge, as Slack's box sets it.
    var quoteStep: Double {
        quoteBarWidth + (pointSize * 12 / 15).rounded()
    }

    /// The quote bar's width (the message list's `quoteBarWidth`, 4 pt at 15 pt).
    var quoteBarWidth: Double {
        max(2, (pointSize * 4 / 15).rounded())
    }

    /// How far code sits inside its box on the leading and trailing side, its border included (the message list's
    /// `codeInset`).
    var codeInset: Double {
        (pointSize * 8 / 15).rounded() + 1
    }

    /// Where the text of `paragraph` starts: after its marker for a list item, after the bar for a quote, inside the
    /// box for code.
    func textIndent(of paragraph: ComposerParagraph?) -> Double {
        let quoted = paragraph?.quoted == true
        return switch paragraph?.block {
        case .bulletedItem, .numberedItem: (quoted ? quotedListText : listText) + nestedListIndent(depth: paragraph?.depth ?? 0)
        case .quote: quoteStep * Double((paragraph?.depth ?? 0) + 1)
        case .codeBlock: quoted ? quotedCodeText : codeInset
        case .heading, .divider, .none: 0
        }
    }

    /// The paragraph style of a paragraph: indentation for lists, quotes and code; code keeps clear of its box's
    /// trailing edge too.
    func paragraphStyle(for paragraph: ComposerParagraph?) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        let indent = textIndent(of: paragraph)
        style.firstLineHeadIndent = indent
        style.headIndent = indent
        if case .codeBlock = paragraph?.block {
            style.tailIndent = -codeInset
        }
        if case .heading = paragraph?.block {
            style.paragraphSpacing = (pointSize * 4 / 15).rounded()
        }
        // A fixed height puts its extra room above the glyphs. Half the room stays above (the fixed height), half goes
        // below as line spacing, so each line is `lineHeight` tall with its glyphs in the middle, on wrapped lines too.
        let line = lineHeight(of: paragraph?.block)
        let face = font(for: .plain, in: paragraph?.block)
        let above = ((line + (face.ascender - face.descender)) / 2).rounded()
        style.minimumLineHeight = above
        style.maximumLineHeight = above
        style.lineSpacing = line - above
        return style
    }

    /// A line's height in `block`: the composer's 22.5 pt line for body text (DESIGN.md C55; Slack's message input sets
    /// 15 pt text on 22.5 pt lines, the reference Slack, 2026-12-05), headings included, and rounded to the
    /// half point; a code block's line is the sent message's (`CodeType.blockLineHeight(besideBody:)`). TextKit 2 keeps a
    /// fixed line height only while the text carries no baseline offset, so the glyphs are centred by the paragraph style
    /// instead (`paragraphStyle(for:)`).
    package func lineHeight(of block: ComposerBlock?) -> Double {
        if case .codeBlock = block {
            return CodeType.blockLineHeight(besideBody: pointSize)
        }
        if case .divider = block {
            // Slack's divider: its rule between its margins.
            return Double(TextScaling.roundedToHalf(CGFloat(pointSize * 17 / 15)))
        }
        return Double(TextScaling.roundedToHalf(CGFloat(Self.bodyLine * (pointSize / Self.standard.pointSize))))
    }

    /// The body line, the one the composer's box counts in.
    static let bodyLine = 22.5

    /// How far to lift `font`'s glyphs in a fixed line of `line`, which sets them at its bottom: Chrome floors the space
    /// above them, so they lift by the rest.
    static func centring(_ font: NSFont, inLine line: Double) -> Double {
        let extra = line - (font.ascender - font.descender)
        return max(extra - (extra / 2).rounded(.down), 0)
    }

    /// How much larger than body text a block's text is.
    private static func scale(of block: ComposerBlock?) -> Double {
        switch block {
        case .heading(.one): 18.0 / 15
        case .heading, .bulletedItem, .numberedItem, .quote, .codeBlock, .divider, .none: 1
        }
    }
}
