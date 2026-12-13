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
    package private(set) var replies: [TimelineItem]
    /// Replies still in the outbox, absent from the stored total.
    private var additionalReplies: Int64 = 0
    /// Who else took part, each with their name in the room: the root's sender, then each person who replied in the order
    /// of their first reply (`ThreadParticipants`), the account left out; the card's head names them under the
    /// conversation's name, as Slack's does ("Greg Taylor and you").
    package let people: [ThreadReplier]
    /// Whether the account took part (wrote the root or replied): the head then ends its people with "you".
    package let withYou: Bool
    /// Whether the replies come from the thread's stored order; false for a thread never opened, whose card shows its
    /// newest reply read by ID, so "Show N more replies" cannot read older ones from the store.
    package let ordered: Bool
    /// How many of the thread's replies the user has not read.
    package let unreadReplies: Int64

    /// A card of `thread` with its `root` row, its newest `replies`, its `people` (and the account when `withYou`) and the
    /// count of its `unreadReplies`, read from the thread's stored order unless `ordered` says otherwise.
    package init(
        thread: ThreadListItem, root: TimelineItem?, replies: [TimelineItem], people: [ThreadReplier] = [], withYou: Bool = false,
        ordered: Bool = true, unreadReplies: Int64 = 0
    ) {
        self.thread = thread
        self.root = root
        self.replies = replies
        self.people = people
        self.withYou = withYou
        self.ordered = ordered
        self.unreadReplies = max(unreadReplies, 0)
    }

    /// Where the New line goes: before the reply at this index of `replies`, the first of the unread replies the card
    /// shows (the newest `unreadReplies` of them, all of them when more are unread than shown); none when every reply is
    /// read or the card shows none. Slack's Threads view draws its red New line there (`threads/028`).
    package var newLine: Int? {
        guard unreadReplies > 0, !replies.isEmpty, additionalReplies == 0 else {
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
        return max(count - (shown - additionalReplies), 0)
    }

    /// The active editor owns a timeline even though the tab displays summary rows. Draw its
    /// pending replies in this card, pairing them with sync just as the full timeline does.
    @MainActor
    package func includingReplies(from model: TimelineModel, preview: Int, submitted: inout Set<TimelineRowID>) -> Self {
        guard model.room == thread.room, model.thread == .thread(root: id) else { return self }
        submitted.formUnion(model.echoesAwaitingDraw.map { .item(.outgoing($0)) })
        guard !model.echoes.isEmpty || !submitted.isEmpty else { return self }
        let placed = Set(replies.map(\.id))
        let timeline = model.rows
        let lastShown = timeline.lastIndex { $0.shownEvent == thread.latest } ?? -1
        let pending = timeline.indices.compactMap { index -> TimelineItem? in
            let row = timeline[index]
            guard !placed.contains(row.id) else { return nil }
            // A confirmed event can replace its echo in this timeline a few frames
            // before the thread summary catches up. Follow just this box's sends
            // across the gap, never pulling an older, collapsed reply forward.
            switch row.content {
            case .outgoing: break
            default:
                guard submitted.contains(row.id), index > lastShown, let event = row.shownEvent,
                    !placed.contains(.item(.event(event))) else { return nil }
            }
            var item = row
            // A card displays separate name rows even for consecutive messages from the same person.
            item.placement.run = .first
            return item
        }
        submitted.formIntersection(pending.map(\.id))
        guard !pending.isEmpty else { return self }
        let paired = TimelineModel.sendsShownAsTheirEvents(pending, in: replies)
        let previous = replies.filter { !paired.contains($0.id) }
        var result = self
        let capacity = max(preview, replies.count)
        result.replies = Array(previous.suffix(max(0, capacity - pending.count))) + pending
        result.additionalReplies = Int64(pending.count - paired.count)
        return result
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
