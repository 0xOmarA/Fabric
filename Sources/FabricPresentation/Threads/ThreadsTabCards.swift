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
    /// The newest replies, oldest first.
    package let replies: [TimelineItem]
    /// Who took part: the root's sender, then each person who replied in the order of their first reply, the account
    /// last (`ThreadParticipants`); the card names them beside the conversation's name, as Slack's does.
    package let people: [UserId]
    /// Whether the replies come from the thread's stored order; false for a thread never opened, whose card shows its
    /// newest reply read by ID, so "Show N more replies" cannot read older ones from the store.
    package let ordered: Bool

    /// A card of `thread` with its `root` row, its newest `replies`, its `people`, read from the thread's stored order
    /// unless `ordered` says otherwise.
    package init(thread: ThreadListItem, root: TimelineItem?, replies: [TimelineItem], people: [UserId] = [], ordered: Bool = true) {
        self.thread = thread
        self.root = root
        self.replies = replies
        self.people = people
        self.ordered = ordered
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
        let shown = Int64(replies.count)
        return max(count - shown, 0)
    }

    /// Whether a row of a thread's timeline shows in a card: its replies do; a card draws no day separator, gap or
    /// boundary, as Slack's Threads view draws none, and no read marker yet (the New line comes with the next slice).
    package static func showsInCard(_ item: TimelineItem) -> Bool {
        switch item.content {
        case .daySeparator, .gap, .boundary, .readMarker: false
        default: true
        }
    }
}
