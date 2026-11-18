internal import AppKit
internal import FabricCore
internal import FabricRichText

/// Writes a document as composer text (the write half of `ComposerSerializer`): one line per paragraph line, list
/// item, quote line, heading or code line, each carrying its block attribute through its terminating newline.
struct ComposerDocumentWriter {
    /// The fonts and paragraph styles.
    let typography: ComposerTypography

    /// The composer text of `document`.
    func write(_ document: RichDocument) -> NSAttributedString {
        let lines = document.blocks.flatMap(lines(of:))
        let output = NSMutableAttributedString()
        for (index, line) in lines.enumerated() {
            for piece in line.pieces {
                output.append(attributed(piece, in: line.kind.block))
            }
            if index < lines.count - 1 {
                output.append(NSAttributedString(string: "\n", attributes: typography.attributes(for: .plain, in: line.kind.block)))
            }
        }
        return output
    }

    /// The lines of one block.
    private func lines(of block: RichBlock) -> [WrittenLine] {
        switch block {
        case .paragraph(let inlines): split(inlines, kind: .plain)
        case .heading(let level, let inlines): split(inlines, kind: .heading(level))
        case .quote(let blocks):
            blocks.isEmpty ? [WrittenLine(kind: .quote, pieces: [])] : blocks.flatMap(lines(of:)).map { WrittenLine(kind: .quote, pieces: $0.pieces) }
        case .list(let style, let items):
            items.flatMap { item -> [WrittenLine] in
                let kind: ComposerLineKind =
                    switch style {
                    case .bulleted: .bulletedItem
                    case .numbered(let start): .numberedItem(start)
                    }
                let inner = item.flatMap(lines(of:))
                return inner.isEmpty ? [WrittenLine(kind: kind, pieces: [])] : inner.map { WrittenLine(kind: kind, pieces: $0.pieces) }
            }
        case .codeBlock(let language, let code):
            code.revealForDisplay().split(separator: "\n", omittingEmptySubsequences: false).map {
                WrittenLine(kind: .code(language), pieces: [.text(String($0), .plain)])
            }
        case .rule:
            []
        case .table, .details, .maths:
            VisibleText.of(RichDocument(blocks: [block])).split(separator: "\n", omittingEmptySubsequences: false).map {
                WrittenLine(kind: .plain, pieces: [.text(String($0), .plain)])
            }
        }
    }

    /// Inline content split into lines at its line breaks.
    private func split(_ inlines: [RichInline], kind: ComposerLineKind) -> [WrittenLine] {
        var pieces: [WrittenPiece] = []
        for inline in inlines {
            flatten(inline, format: .plain, into: &pieces)
        }
        var lines = [WrittenLine(kind: kind, pieces: [])]
        for piece in pieces {
            if case .lineBreak = piece {
                lines.append(WrittenLine(kind: kind, pieces: []))
            } else if let last = lines.indices.last {
                lines[last].pieces.append(piece)
            }
        }
        return lines
    }

    /// The pieces of one inline in an enclosing format.
    private func flatten(_ inline: RichInline, format: InlineFormat, into pieces: inout [WrittenPiece]) {
        switch inline {
        case .text(let text):
            pieces.append(.text(text.revealForDisplay(), format))
        case .styled(let style, let children):
            var inner = format
            inner.styles.insert(style)
            children.forEach { flatten($0, format: inner, into: &pieces) }
        case .link(let target, let children):
            var inner = format
            inner.link = target.url
            children.forEach { flatten($0, format: inner, into: &pieces) }
        case .mention(let target, let children, _):
            pieces.append(.pill(target, VisibleText.of(children)))
        case .colored(_, let children), .spoiler(_, let children):
            children.forEach { flatten($0, format: format, into: &pieces) }
        case .inlineImage(let source, let alt, .customEmote(let title)):
            pieces.append(.emote(EmoteValue(source: source, alt: alt.revealForDisplay(), title: title?.revealForDisplay())))
        case .inlineImage(_, let alt, .picture):
            pieces.append(.text(alt.revealForDisplay(), format))
        case .maths(let source, _):
            pieces.append(.text(source.revealForDisplay(), format))
        case .lineBreak:
            pieces.append(.lineBreak)
        }
    }

    /// One piece as attributed text in a paragraph of `block`.
    private func attributed(_ piece: WrittenPiece, in block: ComposerBlock?) -> NSAttributedString {
        switch piece {
        case .text(let text, let format):
            return NSAttributedString(string: text, attributes: typography.attributes(for: format, in: block))
        case .pill(let target, let display):
            let pill = NSMutableAttributedString(attributedString: NSAttributedString(attachment: PillAttachment(target: target, displayText: display)))
            pill.addAttributes(typography.attributes(for: .plain, in: block), range: NSRange(location: 0, length: pill.length))
            return pill
        case .emote(let emote):
            let attachment = EmoteAttachment(source: emote.source, alt: emote.alt, title: emote.title)
            let written = NSMutableAttributedString(attributedString: NSAttributedString(attachment: attachment))
            written.addAttributes(typography.attributes(for: .plain, in: block), range: NSRange(location: 0, length: written.length))
            return written
        case .lineBreak:
            return NSAttributedString(string: "\n", attributes: typography.attributes(for: .plain, in: block))
        }
    }
}

/// One line being written.
private struct WrittenLine {
    /// Its block kind.
    let kind: ComposerLineKind
    /// Its pieces.
    var pieces: [WrittenPiece]
}

/// A piece of a line.
private enum WrittenPiece {
    /// Text in a format.
    case text(String, InlineFormat)
    /// A pill and its display text.
    case pill(MentionTarget, String)
    /// A custom emote.
    case emote(EmoteValue)
    /// A line break (split off before writing).
    case lineBreak
}
