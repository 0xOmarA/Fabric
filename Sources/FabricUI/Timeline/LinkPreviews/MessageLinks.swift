package import FabricMedia
package import FabricRichText

/// The web links of a message as the preview policy reads them (ES 1.5.8): every link of the shown document in reading
/// order, each marked as prose or as hidden from previews. A link inside inline code or a code block is code, and so is
/// a link inside a spoiler: previewing it would show what the sender hid.
///
/// ```swift
/// let links = MessageLinks.links(in: message.document)
/// ```
nonisolated package enum MessageLinks {
    /// The links of `document`, in reading order.
    package static func links(in document: RichDocument) -> [MessageLink] {
        var found: [MessageLink] = []
        for block in document.blocks {
            collect(block, into: &found)
        }
        return found
    }

    /// The links of one block.
    private static func collect(_ block: RichBlock, into found: inout [MessageLink]) {
        switch block {
        case .paragraph(let inlines), .heading(_, let inlines):
            collect(inlines, placement: .prose, into: &found)
        case .quote(let blocks):
            blocks.forEach { collect($0, into: &found) }
        case .list(_, let items):
            items.joined().forEach { collect($0, into: &found) }
        case .table(let table):
            for row in table.header + table.body {
                for cell in row.cells {
                    cell.content.forEach { collect($0, into: &found) }
                }
            }
        case .details(let summary, let body):
            collect(summary, placement: .prose, into: &found)
            body.forEach { collect($0, into: &found) }
        case .maths(_, let fallback):
            fallback.forEach { collect($0, into: &found) }
        case .codeBlock, .rule:
            break
        }
    }

    /// The links of inline content shown with `placement`.
    private static func collect(_ inlines: [RichInline], placement: LinkPlacement, into found: inout [MessageLink]) {
        for inline in inlines {
            switch inline {
            case .link(let target, let children):
                found.append(MessageLink(text: target.url.rawValue, placement: placement))
                collect(children, placement: placement, into: &found)
            case .styled(.code, let children), .spoiler(_, let children):
                collect(children, placement: .code, into: &found)
            case .styled(_, let children), .colored(_, let children), .mention(_, let children, _):
                collect(children, placement: placement, into: &found)
            case .maths(_, let fallback):
                collect(fallback, placement: placement, into: &found)
            case .text, .inlineImage, .lineBreak:
                break
            }
        }
    }
}
