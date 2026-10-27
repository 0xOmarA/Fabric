internal import FabricCore

/// The text a document shows, as the composer's text storage would hold it: block and line structure as
/// newlines, pills and links as their visible text, no markers, no structure words.
///
/// It is what the send-time check compares (ES 1.7.6, C98): the visible text of the composer's document must
/// equal the visible text of the document the produced HTML parses back into, or the message goes out as
/// plain text exactly as shown. Link disclosure also reads the visible text of a link's children.
package enum VisibleText {
    /// The visible text of a document: blocks on their own lines.
    package static func of(_ document: RichDocument) -> String {
        lines(of: document.blocks).joined(separator: "\n")
    }

    /// The visible text of inline content; a line break is a newline.
    package static func of(_ inlines: [RichInline]) -> String {
        inlines.map(text(of:)).joined()
    }

    /// The lines of blocks.
    private static func lines(of blocks: [RichBlock]) -> [String] {
        blocks.flatMap { block -> [String] in
            switch block {
            case .paragraph(let content), .heading(_, let content): [of(content)]
            case .maths(let source, _): [source.revealForDisplay()]
            case .quote(let blocks): lines(of: blocks)
            case .codeBlock(_, let code): [code.revealForDisplay()]
            case .list(_, let items): items.flatMap { lines(of: $0) }
            case .table(let table):
                (table.header + table.body).map { row in
                    row.cells.map { lines(of: $0.content).joined(separator: " ") }.joined(separator: "\t")
                }
            case .details(let summary, let body): [of(summary)] + lines(of: body)
            case .rule: []
            }
        }
    }

    /// The visible text of one inline.
    private static func text(of inline: RichInline) -> String {
        switch inline {
        case .text(let text): text.revealForDisplay()
        case .styled(_, let children), .link(_, let children), .mention(_, let children, _), .colored(_, let children),
            .spoiler(_, let children):
            of(children)
        case .inlineImage(_, let alt, _): alt.revealForDisplay()
        case .maths(let source, _): source.revealForDisplay()
        case .lineBreak: "\n"
        }
    }
}
