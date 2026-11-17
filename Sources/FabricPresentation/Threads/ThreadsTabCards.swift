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
    /// How many of the thread's replies the user has not read.
    package let unreadReplies: Int64

    /// A card of `thread` with its `root` row, its newest `replies` and the count of its `unreadReplies`.
    package init(thread: ThreadListItem, root: TimelineItem?, replies: [TimelineItem], unreadReplies: Int64 = 0) {
        self.thread = thread
        self.root = root
        self.replies = replies
        self.unreadReplies = max(unreadReplies, 0)
    }

    /// Where the New line goes: before the reply at this index of `replies`, the first of the unread replies the card
    /// shows (the newest `unreadReplies` of them, all of them when more are unread than shown); none when every reply is
    /// read or the card shows none. Slack's Threads view draws its red New line there (`threads/028`).
    package var newLine: Int? {
        guard unreadReplies > 0, !replies.isEmpty else {
            return nil
        }
        return replies.count - Int(min(unreadReplies, Int64(replies.count)))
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
    /// boundary, as Slack's Threads view draws none, and no read marker of its own (a thread timeline places none; the
    /// card places its New line from `unreadReplies`, `newLine`).
    package static func showsInCard(_ item: TimelineItem) -> Bool {
        switch item.content {
        case .daySeparator, .gap, .boundary, .readMarker: false
        default: true
        }
    }
}
