package import FabricCore
internal import FabricSync

/// One thread as the Threads tab shows it (DESIGN.md C54, Slack's Threads view `threads/028`, `031`): a card holding the
/// root as a real timeline row and the thread's newest replies as real timeline rows, with the read marker (the New line)
/// where the thread's unread replies start and the count of the replies the card does not show (`hidden`, "Show N more
/// replies"). Built from the same snapshot as the thread list (`ThreadListDefinition` with `cardReplies` above zero):
/// each thread's rows come from its thread timeline's own read at the live end, so a row in a card is the row the thread
/// card and the conversation draw.
///
/// ```swift
/// let cards = output.cards   // ThreadListOutput with ThreadListParameters(…, cardReplies: 1)
/// ```
nonisolated package struct ThreadsTabCard: Sendable, Equatable, Identifiable {
    /// The thread as the list reads it: its root's id, reply count, participation and unread mark.
    package let thread: ThreadListItem
    /// The root as a timeline row; none while the store lacks it (`thread.root` says how its fetch stands).
    package let root: TimelineItem?
    /// The newest replies, oldest first, with the read marker before the first unread one.
    package let replies: [TimelineItem]

    /// A card of `thread` with its `root` row and its newest `replies`.
    package init(thread: ThreadListItem, root: TimelineItem?, replies: [TimelineItem]) {
        self.thread = thread
        self.root = root
        self.replies = replies
    }

    /// The root's event.
    package var id: EventId {
        thread.id
    }

    /// The replies the card does not show: the thread's reply count less the replies among its rows, never below zero.
    package var hidden: Int64 {
        let count: Int64 =
            switch thread.replies {
            case .exact(let count): count
            case .approximate(atLeast: let count): count
            }
        let shown = Int64(replies.count { if case .readMarker = $0.content { false } else { true } })
        return max(count - shown, 0)
    }

    /// Whether a row of a thread's timeline shows in a card: replies and the read marker do; a card draws no day
    /// separator, gap or boundary, as Slack's Threads view draws none.
    package static func showsInCard(_ item: TimelineItem) -> Bool {
        switch item.content {
        case .daySeparator, .gap, .boundary: false
        default: true
        }
    }
}
