internal import FabricCore

/// The plain-text fallback of a spoiler in an outgoing `body` (`instant_messaging.md` 319 to 343): `[Spoiler]`, or
/// `[Spoiler for <reason>]` when the spoiler states one. The hidden text never reaches the `body`, which text-only
/// clients, notifications and push gateways show. The forms are the spec's English wire strings and are not localised;
/// the reason is user text, revealed like every other text of the body.
///
/// The spec also "strongly encourages" uploading the hidden text and linking its `mxc://` URI from the fallback. Fabric
/// does not: in an encrypted room an `mxc://` link in `body` cannot carry decryption keys, so the text would go to the
/// media repository as plaintext and the server would read what end-to-end encryption hides (ES 1.7.6).
///
/// ```swift
/// SpoilerFallback.text(for: .stated(UserText("plot")))   // "[Spoiler for plot]"
/// let shown = SpoilerFallback.replacing(in: draft)          // every spoiler as its fallback text
/// ```
package enum SpoilerFallback {
    /// The fallback of a spoiler with `reason`.
    package static func text(for reason: SpoilerReason) -> String {
        switch reason {
        case .unstated: "[Spoiler]"
        case .stated(let reason): "[Spoiler for \(reason.revealForDisplay())]"
        }
    }

    /// `document` with every spoiler replaced by its fallback text, so its visible text is what an outgoing plain `body`
    /// may say.
    package static func replacing(in document: RichDocument) -> RichDocument {
        RichDocument(blocks: document.blocks.map(block))
    }

    /// One block with its spoilers replaced.
    private static func block(_ block: RichBlock) -> RichBlock {
        switch block {
        case .paragraph(let content): .paragraph(inlines(content))
        case .heading(let level, let content): .heading(level, inlines(content))
        case .quote(let blocks): .quote(blocks.map(Self.block))
        case .list(let style, let items): .list(style, items: items.map { $0.map(Self.block) })
        case .details(let summary, let body): .details(summary: inlines(summary), body: body.map(Self.block))
        case .table(let table): .table(Self.table(table))
        case .maths(let source, let fallback): .maths(source: source, fallback: fallback.map(Self.block))
        case .codeBlock, .rule: block
        }
    }

    /// A table with its spoilers replaced.
    private static func table(_ table: RichTable) -> RichTable {
        let caption: TableCaption =
            switch table.caption {
            case .absent: .absent
            case .present(let content): .present(inlines(content))
            }
        let row = { (row: RichTableRow) in RichTableRow(cells: row.cells.map { RichTableCell(role: $0.role, content: $0.content.map(Self.block)) }) }
        return RichTable(caption: caption, header: table.header.map(row), body: table.body.map(row))
    }

    /// Inline content with its spoilers replaced.
    private static func inlines(_ content: [RichInline]) -> [RichInline] {
        content.map(inline)
    }

    /// One inline with its spoilers replaced.
    private static func inline(_ inline: RichInline) -> RichInline {
        switch inline {
        case .spoiler(let reason, _): .text(UserText(text(for: reason)))
        case .styled(let style, let children): .styled(style, inlines(children))
        case .link(let target, let children): .link(target, inlines(children))
        case .mention(let target, let children, let action): .mention(target, inlines(children), action: action)
        case .colored(let colors, let children): .colored(colors, inlines(children))
        case .maths(let source, let fallback): .maths(source: source, fallback: inlines(fallback))
        case .text, .inlineImage, .lineBreak: inline
        }
    }
}
