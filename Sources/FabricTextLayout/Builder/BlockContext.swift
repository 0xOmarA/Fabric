/// Where the block being written sits: its indent, the quotes around it, its list depth and the space before it.
///
/// Each nesting step returns a new context, so a block's placement is a value computed from its ancestors and
/// nothing has to be undone when the walk leaves a quote or a list.
struct BlockContext {
    /// The leading indent of the block's lines.
    let indent: Double
    /// The leading-edge positions of the bars of the enclosing quotes, outermost first.
    let quoteBars: [Double]
    /// How many lists enclose the block.
    let listDepth: Int
    /// The space before the block's first paragraph.
    let spacing: Double
    /// Which quote each bar belongs to, so the bars of two quotes in a row stay apart.
    var quotes: [Int] = []

    /// The context of a document's top-level blocks.
    static func root(_ metrics: StyleMetrics) -> BlockContext {
        BlockContext(indent: 0, quoteBars: [], listDepth: 0, spacing: metrics.blockSpacing)
    }

    /// The same context with `spacing` before the block.
    func spaced(_ spacing: Double) -> BlockContext {
        BlockContext(indent: indent, quoteBars: quoteBars, listDepth: listDepth, spacing: spacing, quotes: quotes)
    }

    /// The context inside quote `identity`: a bar at the current indent and the text one quote step further in.
    func quoted(_ metrics: StyleMetrics, identity: Int) -> BlockContext {
        BlockContext(
            indent: indent + metrics.quoteStep, quoteBars: quoteBars + [indent], listDepth: listDepth, spacing: spacing,
            quotes: quotes + [identity])
    }

    /// The context of a list's item content: one list step further in and one level deeper.
    func listed(_ metrics: StyleMetrics) -> BlockContext {
        BlockContext(indent: indent + metrics.listStep, quoteBars: quoteBars, listDepth: listDepth + 1, spacing: spacing, quotes: quotes)
    }

    /// The context `amount` further in, for an open `details` body.
    func indented(_ amount: Double) -> BlockContext {
        BlockContext(indent: indent + amount, quoteBars: quoteBars, listDepth: listDepth, spacing: spacing, quotes: quotes)
    }

    /// The width a paragraph's text has in a column of `width`: the column less the indent, which layout limits to
    /// half the column (`ParagraphFormat.indents(within:)`).
    func textWidth(within width: Double) -> Double {
        max(width - min(indent, width / 2), 1)
    }

    /// The format of a paragraph of `role` in this context: every line at the indent.
    func format(_ role: ParagraphRole) -> ParagraphFormat {
        ParagraphFormat(
            role: role, leadingIndent: indent, followingIndent: indent, quoteBars: quoteBars, spacingBefore: spacing, quotes: quotes)
    }

    /// The format of a list item's first paragraph: the marker at the indent, the text and the following lines at
    /// `contentIndent`.
    func listItemFormat(contentIndent: Double, marker: ListMarkerTab, leadingIndent: Double? = nil) -> ParagraphFormat {
        ParagraphFormat(
            role: .listItem, leadingIndent: leadingIndent ?? indent, followingIndent: contentIndent, quoteBars: quoteBars,
            spacingBefore: spacing, marker: marker, quotes: quotes)
    }
}
