package import FabricCore

/// What the timeline shows for a maths element (`data-mx-maths`, ES 1.7.2) that the maths typesetter cannot set: the
/// sender's HTML fallback, or the LaTeX source when the fallback shows nothing.
///
/// FabricTextLayout typesets the formulas it can parse (W12.6, CR-W12-46); for any other, `instant_messaging.md` says
/// a client SHOULD present the fallback representation. A fallback with nothing to show (`<div data-mx-maths="\foo">
/// </div>`) would leave the message blank, so the source is shown instead, in monospace. The text layout, the table
/// cell flattening, the spoiler and `details` counters and the timeline's one-line text all decide through this one
/// rule, so what is counted and announced is what is drawn. The composer and the send-time check (ES 1.7.6) keep
/// reading the source through `VisibleText.of`.
package enum MathsDisplay<Content: Sendable & Hashable>: Sendable, Hashable {
    /// The sender's fallback content, drawn like any other content in the body font.
    case fallback(Content)
    /// The LaTeX source, drawn in monospace, because the fallback shows nothing.
    case source(UserText)
}

/// The rule for block maths.
extension MathsDisplay where Content == [RichBlock] {
    /// What a `div data-mx-maths` with `source` and `fallback` shows.
    package static func of(source: UserText, fallback: [RichBlock]) -> MathsDisplay {
        ShownContent.any(fallback) ? .fallback(fallback) : .source(source)
    }
}

/// The rule for inline maths.
extension MathsDisplay where Content == [RichInline] {
    /// What a `span data-mx-maths` with `source` and `fallback` shows.
    package static func of(source: UserText, fallback: [RichInline]) -> MathsDisplay {
        ShownContent.any(fallback) ? .fallback(fallback) : .source(source)
    }
}

/// Whether content shows anything when drawn: text that is not only whitespace, an inline image, a pill (never empty,
/// ES 1.7.4), a list item marker or a `details` disclosure marker. Line breaks, rules and empty wrappers show nothing.
private enum ShownContent {
    /// Whether any of `blocks` shows something.
    static func any(_ blocks: [RichBlock]) -> Bool {
        blocks.contains { block in
            switch block {
            case .paragraph(let content), .heading(_, let content): any(content)
            case .quote(let inner): any(inner)
            case .codeBlock(_, let code): hasText(code)
            case .list(_, let items): !items.isEmpty
            case .table(let table): tableShows(table)
            case .details: true
            case .rule: false
            case .maths(let source, let fallback): any(fallback) || hasText(source)
            }
        }
    }

    /// Whether any of `inlines` shows something.
    static func any(_ inlines: [RichInline]) -> Bool {
        inlines.contains { inline in
            switch inline {
            case .text(let text): hasText(text)
            case .styled(_, let children), .link(_, let children), .colored(_, let children), .spoiler(_, let children):
                any(children)
            case .mention, .inlineImage: true
            case .maths(let source, let fallback): any(fallback) || hasText(source)
            case .lineBreak: false
            }
        }
    }

    /// Whether a table's caption or any cell shows something.
    private static func tableShows(_ table: RichTable) -> Bool {
        if case .present(let caption) = table.caption, any(caption) {
            return true
        }
        return (table.header + table.body).flatMap(\.cells).contains { any($0.content) }
    }

    /// Whether `text` has a character that is not whitespace.
    private static func hasText(_ text: UserText) -> Bool {
        text.revealForDisplay().contains { !$0.isWhitespace }
    }
}
