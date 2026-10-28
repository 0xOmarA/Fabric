internal import FabricCore

/// The text a document shows, as the composer's text storage would hold it: block and line structure as
/// newlines, pills and links as their visible text, no markers, no structure words.
///
/// It is what the send-time check compares (ES 1.7.6, C98): the visible text of the composer's document must
/// equal the visible text of the document the produced HTML parses back into, or the message goes out as
/// plain text exactly as shown. Link disclosure also reads the visible text of a link's children. Both read a
/// maths element as its source, because the composer edits maths as source; the timeline, which draws the sender's
/// fallback (`MathsDisplay`), reads `shown(of:)` instead.
package enum VisibleText {
    /// The visible text of a document: blocks on their own lines, maths as its source.
    package static func of(_ document: RichDocument) -> String {
        lines(of: document.blocks, maths: .source).joined(separator: "\n")
    }

    /// The visible text of inline content, maths as its source; a line break is a newline.
    package static func of(_ inlines: [RichInline]) -> String {
        text(of: inlines, maths: .source)
    }

    /// The text the timeline draws for a document: like `of(_:)`, except that maths reads as what `MathsDisplay`
    /// shows, so a one-line summary of a message (`TimelineText.summary`) says what its row draws.
    package static func shown(of document: RichDocument) -> String {
        lines(of: document.blocks, maths: .shown).joined(separator: "\n")
    }

    /// The lines of blocks.
    private static func lines(of blocks: [RichBlock], maths: MathsReading) -> [String] {
        blocks.flatMap { block -> [String] in
            switch block {
            case .paragraph(let content), .heading(_, let content): [text(of: content, maths: maths)]
            case .maths(let source, let fallback):
                switch maths {
                case .source: [source.revealForDisplay()]
                case .shown:
                    switch MathsDisplay.of(source: source, fallback: fallback) {
                    case .fallback(let blocks): lines(of: blocks, maths: maths)
                    case .source(let source): [source.revealForDisplay()]
                    }
                }
            case .quote(let blocks): lines(of: blocks, maths: maths)
            case .codeBlock(_, let code): [code.revealForDisplay()]
            case .list(_, let items): items.flatMap { lines(of: $0, maths: maths) }
            case .table(let table):
                (table.header + table.body).map { row in
                    row.cells.map { lines(of: $0.content, maths: maths).joined(separator: " ") }.joined(separator: "\t")
                }
            case .details(let summary, let body): [text(of: summary, maths: maths)] + lines(of: body, maths: maths)
            case .rule: []
            }
        }
    }

    /// The visible text of inline content.
    private static func text(of inlines: [RichInline], maths: MathsReading) -> String {
        inlines.map { text(of: $0, maths: maths) }.joined()
    }

    /// The visible text of one inline.
    private static func text(of inline: RichInline, maths: MathsReading) -> String {
        switch inline {
        case .text(let text): text.revealForDisplay()
        case .styled(_, let children), .link(_, let children), .mention(_, let children, _), .colored(_, let children),
            .spoiler(_, let children):
            text(of: children, maths: maths)
        case .inlineImage(_, let alt, _): alt.revealForDisplay()
        case .maths(let source, let fallback):
            switch maths {
            case .source: source.revealForDisplay()
            case .shown:
                switch MathsDisplay.of(source: source, fallback: fallback) {
                case .fallback(let inlines): text(of: inlines, maths: maths)
                case .source(let source): source.revealForDisplay()
                }
            }
        case .lineBreak: "\n"
        }
    }
}

/// Which side of a maths element a reading takes.
private enum MathsReading {
    /// The LaTeX source, as the composer edits it.
    case source
    /// What the timeline draws (`MathsDisplay`).
    case shown
}
