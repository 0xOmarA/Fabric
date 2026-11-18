internal import FabricSync

/// Marks each rich reply whose original is the row directly above it in a list a card shows (DESIGN.md C52): such a reply
/// shows only its "replied to" context, since the quote would repeat the line just read. The mark belongs to the list,
/// not to the event, so it is set over the rows a card is about to show and changes when a row comes between them.
///
/// ```swift
/// let shown = ReplyAdjacency.marked(rows)
/// ```
nonisolated package enum ReplyAdjacency {
    /// `rows` with every reply's `originalAbove` saying whether its original is the row before it.
    package static func marked(_ rows: [TimelineItem]) -> [TimelineItem] {
        var marked = rows
        for index in rows.indices {
            guard case .to(var quote) = rows[index].content.reply else {
                continue
            }
            let above = index > rows.startIndex && rows[index - 1].answers(to: .item(.event(quote.event)))
            guard quote.originalAbove != above else {
                continue
            }
            quote.originalAbove = above
            marked[index] = TimelineItem(id: rows[index].id, content: rows[index].content.replacingReply(.to(quote)))
        }
        return marked
    }
}
