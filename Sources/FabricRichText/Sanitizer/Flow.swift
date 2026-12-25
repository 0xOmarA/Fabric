internal import FabricCore

/// Content in document order before it is grouped into blocks: inline runs become paragraphs.
enum FlowItem: Sendable, Hashable {
    case inline(RichInline)
    /// A complete block.
    case block(RichBlock)
}

/// What wrapping does with links already inside the wrapped blocks.
enum NestedLinks {
    /// Keep them (style and colour wrappers).
    case keep
    /// Replace them by their content (link and mention wrappers).
    case unwrap

    /// `inlines` as this choice leaves them before they are wrapped.
    func applied(to inlines: [RichInline]) -> [RichInline] {
        switch self {
        case .keep: inlines
        case .unwrap: InlineNormalizer.unlinked(inlines)
        }
    }
}

/// Grouping of flow into blocks or inlines, with whitespace normalised where a paragraph is finished.
enum Flow {
    case html
    case draft

    private func finish(_ inlines: [RichInline]) -> [RichInline] {
        switch self {
        case .html: InlineNormalizer.normalize(inlines)
        case .draft: InlineNormalizer.restore(inlines)
        }
    }

    /// The blocks of `items`: each maximal run of inline items becomes a normalised paragraph, dropped when
    /// nothing visible is left.
    func blocks(_ items: [FlowItem]) -> [RichBlock] {
        var blocks: [RichBlock] = []
        var run: [RichInline] = []
        for item in items {
            switch item {
            case .inline(let inline):
                run.append(inline)
            case .block(let block):
                appendParagraph(run, to: &blocks)
                run.removeAll()
                blocks.append(block)
            }
        }
        appendParagraph(run, to: &blocks)
        return blocks
    }

    /// The normalised inlines of `items` for a place that holds only inline content (a heading, a summary, a
    /// caption, inline maths): blocks are flattened, each on its own line.
    func inlines(_ items: [FlowItem]) -> [RichInline] {
        let flattened = items.reduce(into: [RichInline]()) { result, item in
            switch item {
            case .inline(let inline):
                result.append(inline)
            case .block(let block):
                if !result.isEmpty {
                    result.append(.lineBreak)
                }
                result.append(contentsOf: Self.inlines(of: block))
            }
        }
        return finish(flattened)
    }

    /// `items` wrapped by `wrapper`: inline runs are wrapped as a whole, and blocks get the wrapper applied to
    /// their inline content, so `<b><p>a</p></b>` is a bold paragraph. A link or mention wrapper first
    /// unwraps the links its blocks already hold (`nested: .unwrap`), because links never nest.
    static func wrap(
        _ items: [FlowItem], nested: NestedLinks = .keep, _ wrapper: ([RichInline]) -> RichInline
    ) -> [FlowItem] {
        var result: [FlowItem] = []
        var run: [RichInline] = []
        for item in items {
            switch item {
            case .inline(let inline):
                run.append(inline)
            case .block(let block):
                if !run.isEmpty {
                    result.append(.inline(wrapper(nested.applied(to: run))))
                    run.removeAll()
                }
                result.append(.block(wrap(block) { wrapper(nested.applied(to: $0)) }))
            }
        }
        if !run.isEmpty {
            result.append(.inline(wrapper(nested.applied(to: run))))
        }
        return result
    }

    /// Adds a paragraph of `run` when normalisation leaves something.
    private func appendParagraph(_ run: [RichInline], to blocks: inout [RichBlock]) {
        guard !run.isEmpty else {
            return
        }
        let normalized = finish(run)
        if !normalized.isEmpty {
            blocks.append(.paragraph(normalized))
        }
    }

    /// `block` with `wrapper` applied to the inline content it holds.
    private static func wrap(_ block: RichBlock, _ wrapper: ([RichInline]) -> RichInline) -> RichBlock {
        switch block {
        case .paragraph(let content): .paragraph(wrapNonEmpty(content, wrapper))
        case .heading(let level, let content): .heading(level, wrapNonEmpty(content, wrapper))
        case .quote(let blocks): .quote(blocks.map { wrap($0, wrapper) })
        case .list(let style, let items): .list(style, items: items.map { $0.map { wrap($0, wrapper) } })
        case .details(let summary, let body):
            .details(summary: wrapNonEmpty(summary, wrapper), body: body.map { wrap($0, wrapper) })
        case .codeBlock, .table, .rule, .maths: block
        }
    }

    /// `content` inside `wrapper`, or nothing when there is no content to wrap.
    private static func wrapNonEmpty(_ content: [RichInline], _ wrapper: ([RichInline]) -> RichInline) -> [RichInline] {
        content.isEmpty ? content : [wrapper(content)]
    }

    /// The inline content of a block flattened into lines.
    private static func inlines(of block: RichBlock) -> [RichInline] {
        switch block {
        case .paragraph(let content), .heading(_, let content):
            return content
        case .quote(let blocks), .maths(_, let blocks):
            return joinedLines(blocks.map(inlines(of:)))
        case .list(_, let items):
            return joinedLines(items.map { joinedLines($0.map(inlines(of:))) })
        case .details(let summary, let body):
            return joinedLines([summary] + body.map(inlines(of:)))
        case .codeBlock(_, let code):
            let lines = code.revealForDisplay().split(separator: "\n", omittingEmptySubsequences: false)
            return [.styled(.code, joinedLines(lines.map { [.text(String($0))] }))]
        case .table(let table):
            let rows = table.header + table.body
            return joinedLines(rows.map { row in
                row.cells.flatMap { cell in [RichInline.text(" ")] + joinedLines(cell.content.map(inlines(of:))) }
            })
        case .rule:
            return []
        }
    }

    /// Lines joined with line breaks, empty lines skipped.
    private static func joinedLines(_ lines: [[RichInline]]) -> [RichInline] {
        lines.filter { !$0.isEmpty }.enumerated().flatMap { index, line in index == 0 ? line : [.lineBreak] + line }
    }
}
