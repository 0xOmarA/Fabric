import FabricCore
import FabricProtocol

@testable import FabricRichText

/// A compact, complete text form of a document for goldens and failure messages.
///
/// `UserText` hides its text from reflection, so `#expect(a == b)` would print nothing useful; tests compare
/// dumps instead. The form names every part of the tree:
/// `p("Hello " b("world") br a<https://x.org>("x"))`, `quote[p("q")]`, `ul[[p("a")] [p("b")]]`,
/// `code<swift>"let x"`, `img<mxc://s/m|alt|10x20>`, `@<@alice:example.org>("Alice")`.
enum DocumentDump {
    /// The dump of a document: its blocks separated by spaces.
    static func dump(_ document: RichDocument) -> String {
        blocks(document.blocks)
    }

    /// The dump of blocks.
    static func blocks(_ blocks: [RichBlock]) -> String {
        blocks.map(block).joined(separator: " ")
    }

    /// The dump of inlines.
    static func inlines(_ inlines: [RichInline]) -> String {
        inlines.map(inline).joined(separator: " ")
    }

    /// The dump of one block.
    private static func block(_ block: RichBlock) -> String {
        switch block {
        case .paragraph(let content): "p(\(inlines(content)))"
        case .heading(let level, let content): "h\(level.rawValue)(\(inlines(content)))"
        case .quote(let content): "quote[\(blocks(content))]"
        case .codeBlock(.unspecified, let code): "code\(quoted(code.revealForDisplay()))"
        case .codeBlock(.named(let name), let code): "code<\(name.rawValue)>\(quoted(code.revealForDisplay()))"
        case .list(.bulleted, let items): "ul[\(items.map { "[\(blocks($0))]" }.joined(separator: " "))]"
        case .list(.numbered(let start), let items):
            "ol\(start.value)[\(items.map { "[\(blocks($0))]" }.joined(separator: " "))]"
        case .table(let table): self.table(table)
        case .details(let summary, let body): "details(\(inlines(summary)))[\(blocks(body))]"
        case .rule: "hr"
        case .maths(let source, let fallback): "maths\(quoted(source.revealForDisplay()))[\(blocks(fallback))]"
        }
    }

    /// The dump of a table.
    private static func table(_ table: RichTable) -> String {
        let caption: String =
            switch table.caption {
            case .absent: ""
            case .present(let content): "caption(\(inlines(content))) "
            }
        let rows = { (rows: [RichTableRow]) in
            rows.map { row in
                "tr[" + row.cells.map { cell in "\(cell.role == .header ? "th" : "td")[\(blocks(cell.content))]" }
                    .joined(separator: " ") + "]"
            }.joined(separator: " ")
        }
        return "table{\(caption)head[\(rows(table.header))] body[\(rows(table.body))]}"
    }

    /// The dump of one inline.
    private static func inline(_ inline: RichInline) -> String {
        switch inline {
        case .text(let text): quoted(text.revealForDisplay())
        case .styled(let style, let children): "\(styleName(style))(\(inlines(children)))"
        case .link(let target, let children):
            "a<\(target.url.rawValue)\(target.disclosure == .destinationDiffers ? "|differs" : "")>(\(inlines(children)))"
        case .mention(let target, let children, let action): "@<\(mention(target))\(action.map { "!" + $0.rawValue } ?? "")>(\(inlines(children)))"
        case .colored(let colors, let children):
            "color<\(colors.foregroundColor?.hexString ?? "-")/\(colors.backgroundColor?.hexString ?? "-")>(\(inlines(children)))"
        case .spoiler(.unstated, let children): "spoiler(\(inlines(children)))"
        case .spoiler(.stated(let reason), let children):
            "spoiler<\(reason.revealForDisplay())>(\(inlines(children)))"
        case .inlineImage(let source, let alt, .picture(let size)): "img<\(source.rawValue)|\(alt.revealForDisplay())|\(self.size(size))>"
        case .inlineImage(let source, let alt, .customEmote(let title)):
            "emote<\(source.rawValue)|\(alt.revealForDisplay())|\(title?.revealForDisplay() ?? "-")>"
        case .maths(let source, let fallback): "math\(quoted(source.revealForDisplay()))(\(inlines(fallback)))"
        case .lineBreak: "br"
        }
    }

    /// The name of a style in dumps.
    private static func styleName(_ style: InlineStyle) -> String {
        switch style {
        case .bold: "b"
        case .italic: "i"
        case .underline: "u"
        case .strikethrough: "s"
        case .superscript: "sup"
        case .subscript: "sub"
        case .code: "c"
        }
    }

    /// The dump of a mention target.
    private static func mention(_ target: MentionTarget) -> String {
        switch target {
        case .user(let user): user.rawValue
        case .room(let room, let via): room.rawValue + viaSuffix(via)
        case .event(let room, let event, let via): "\(room.rawValue)/\(event.rawValue)" + viaSuffix(via)
        case .roomNotification: "@room"
        }
    }

    /// `?via=a,b` or nothing.
    private static func viaSuffix(_ via: [ServerName]) -> String {
        via.isEmpty ? "" : "?via=" + via.map(\.rawValue).joined(separator: ",")
    }

    /// The dump of a declared size.
    private static func size(_ size: DeclaredSize) -> String {
        switch size {
        case .valid(let pixels): "\(pixels.width)x\(pixels.height)"
        case .invalid: "invalid"
        case .absent: "-"
        }
    }

    /// Text in double quotes with quotes, backslashes and newlines escaped.
    private static func quoted(_ text: String) -> String {
        "\"" + text.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"").replacing("\n", with: "\\n") + "\""
    }
}
