internal import AppKit
internal import FabricCore
internal import FabricRichText

/// Writes a document as composer text (the write half of `ComposerSerializer`): one line per paragraph line, list
/// item, quote line, heading or code line, each carrying its block attribute through its terminating newline.
struct ComposerDocumentWriter {
    /// The fonts and paragraph styles.
    let typography: ComposerTypography
    var handles: Set<UserId> = []

    /// The composer text of `document`.
    func write(_ document: RichDocument, typedAddresses: Set<Int> = []) -> NSAttributedString {
        let lines = document.blocks.flatMap { self.lines(of: $0) }
        let output = NSMutableAttributedString()
        for (index, line) in lines.enumerated() {
            let paragraph = line.kind.block.map { ComposerParagraph($0, depth: line.depth, quoted: line.quoted) }
            for piece in line.pieces {
                if case .linkChip(let url) = piece, typedAddresses.contains(output.length) {
                    var format = InlineFormat.plain
                    format.setLink(url, showing: url.rawValue)
                    output.append(typography.text(url.rawValue, format: format, in: paragraph))
                } else {
                    output.append(attributed(piece, in: paragraph))
                }
            }
            if index < lines.count - 1 {
                output.append(typography.text("\n", in: paragraph))
            }
        }
        return output
    }

    /// How many editor lines this source block owns, including blank lines; a rule owns its divider line.
    func lineCount(of block: RichBlock) -> Int {
        lines(of: block).count
    }

    /// The lines of one block; a list's items are at `depth`, the lists nested in them one deeper.
    private func lines(of block: RichBlock, depth: Int = 0) -> [WrittenLine] {
        switch block {
        case .paragraph(let inlines): split(inlines, kind: .plain)
        case .heading(let level, let inlines): split(inlines, kind: .heading(level))
        case .quote(let blocks):
            blocks.isEmpty ? [WrittenLine(kind: .quote, pieces: [])] : blocks.flatMap { lines(of: $0) }.map { line in
                // Lists and code keep their kind inside the quote; every other line is one of its quote lines.
                switch line.kind {
                case .bulletedItem, .numberedItem, .code: WrittenLine(kind: line.kind, pieces: line.pieces, depth: line.depth, quoted: true)
                case .quote: WrittenLine(kind: .quote, pieces: line.pieces, depth: line.depth + 1)
                case .plain, .heading, .rule: WrittenLine(kind: .quote, pieces: line.pieces)
                }
            }
        case .list(let style, let items):
            items.flatMap { item -> [WrittenLine] in
                let kind: ComposerLineKind =
                    switch style {
                    case .bulleted: .bulletedItem
                    case .numbered(let start): .numberedItem(start)
                    }
                var written: [WrittenLine] = []
                for block in item {
                    if case .list = block {
                        if written.isEmpty {
                            written.append(WrittenLine(kind: kind, pieces: [], depth: depth))
                        }
                        written += lines(of: block, depth: depth + 1)
                    } else {
                        written += lines(of: block).map { WrittenLine(kind: kind, pieces: $0.pieces, depth: depth) }
                    }
                }
                return written.isEmpty ? [WrittenLine(kind: kind, pieces: [], depth: depth)] : written
            }
        case .codeBlock(let language, let code):
            code.revealForDisplay().split(separator: "\n", omittingEmptySubsequences: false).map {
                WrittenLine(kind: .code(language), pieces: [.text(String($0), .plain)])
            }
        case .rule:
            [WrittenLine(kind: .rule, pieces: [])]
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
        case .link(let target, let children) where format.styles.isEmpty && children == [.text(target.url.rawValue)]:
            // A link whose text is its address, as a rich paste brings one, is Slack's link chip.
            pieces.append(.linkChip(target.url))
        case .link(let target, let children):
            var inner = format
            inner.setLink(target.url, showing: VisibleText.of(children))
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

    /// One piece as attributed text in `block`.
    private func attributed(_ piece: WrittenPiece, in block: ComposerParagraph?) -> NSAttributedString {
        switch piece {
        case .text(let text, let format):
            return typography.text(text, format: format, in: block)
        case .pill(let target, let display):
            if case .event = target, display == target.matrixToURL, let chip = typography.messageChip(display) {
                return typography.attachmentText(chip, in: block)
            }
            let showID: Bool = if case .user(let user) = target { handles.contains(user) } else { false }
            return typography.attachmentText(PillAttachment(target: target, displayText: display, showID: showID), in: block)
        case .emote(let emote):
            let attachment = EmoteAttachment(source: emote.source, alt: emote.alt, title: emote.title)
            return typography.attachmentText(attachment, in: block)
        case .linkChip(let url):
            return typography.attachmentText(typography.messageChip(url.rawValue) ?? LinkChipAttachment(url: url), in: block)
        case .lineBreak:
            return typography.text("\n", in: block)
        }
    }
}

/// One line being written.
private struct WrittenLine {
    /// Its block kind.
    let kind: ComposerLineKind
    var pieces: [WrittenPiece]
    /// A list item's nesting depth.
    var depth = 0
    /// Whether a list item or code line sits inside a quote.
    var quoted = false
}

/// A piece of a line.
private enum WrittenPiece {
    case text(String, InlineFormat)
    /// A pill and its display text.
    case pill(MentionTarget, String)
    /// A custom emote.
    case emote(EmoteValue)
    case linkChip(LinkURL)
    /// A line break (split off before writing).
    case lineBreak
}
