internal import FabricCore
internal import FabricProtocol
internal import FabricStore

/// The reaction aggregate formula (DC 8.4, spec "Event annotations", relations modes 2 and 3).
enum ReactionAggregateFormula {
    /// The aggregates of `target`, one per grouping key, in key order.
    ///
    /// Each valid annotation sender counts once per key however many annotations they sent (the spec's
    /// deduplication), the user's outgoing reaction adds one unless the user already has a confirmed one
    /// with that key, and a key exists while either contributes. The outgoing contribution disappears in
    /// the transaction that stores the real reaction, so a local and a remote echo never count twice.
    static func aggregates(
        of target: EventNid, annotations: [AnnotationInput], outgoing: [OutgoingContribution], ownUser: UserNid?
    ) -> [ReactionAggregateValue] {
        let confirmed = Dictionary(grouping: annotations) { NormalizedKey($0.key.normalized) }
        let pending = Dictionary(
            grouping: outgoing.compactMap { contribution -> OutgoingReaction? in
                guard case .reaction(let reaction) = contribution, reaction.target == target else {
                    return nil
                }
                return reaction
            },
            by: { NormalizedKey($0.key.normalized) })
        return Set(confirmed.keys).union(pending.keys).sorted().compactMap { key in
            let group = confirmed[key] ?? []
            let ownRelating = ownUser.flatMap { own in group.filter { $0.sender == own }.map(\.relating).min() }
            let ownOutgoing = pending[key]?.min { $0.createdCommit < $1.createdCommit }
            let senders = Int64(Set(group.map(\.sender)).count)
            let outgoingCount: Int64 = ownOutgoing != nil && ownRelating == nil ? 1 : 0
            guard let firstOrder = group.map(\.firstCommit).min() ?? ownOutgoing?.createdCommit else {
                return nil
            }
            return ReactionAggregateValue(
                target: target, key: key, count: senders + outgoingCount, ownRelating: ownRelating,
                ownOutgoing: ownOutgoing?.transaction, firstOrder: firstOrder)
        }
    }
}

/// The thread summary formula (DC 8.5 "Existence", "Thread list", 8.9).
enum ThreadSummaryFormula {
    /// The summary of the thread of `root`, or `nil` when no valid reply is known.
    ///
    /// The summary exists without the root (a placeholder root, C89). The latest reply is the placed reply
    /// with the greatest main-sequence key, or, when no reply is placed in the main sequence, the reply
    /// first stored last; the thread list orders by that reply's server time, then by its commit
    /// (`ThreadRootsQuery`). Participation follows the spec and Slack: the user sent the root or a reply, or was mentioned in the
    /// thread (`mentioned`, the owner's report R18). The root's stored bundle contributes only its `m.thread.count`,
    /// kept as a hint (8.9).
    static func summary(
        of root: EventNid, replies: [ThreadReplyInput], rootEvent: RelationEvent?, ownUser: UserNid?, mentioned: Bool = false
    ) -> ThreadSummaryValue? {
        let placed = replies.compactMap { input -> PlacedReply? in
            guard case .placed(let key) = input.mainPosition else {
                return nil
            }
            return PlacedReply(reply: input.reply, key: key)
        }
        let latest =
            placed.max { $0.key.lexicographicallyPrecedes($1.key) }?.reply
            ?? replies.map(\.reply).max { ($0.firstCommit, $0.relating) < ($1.firstCommit, $1.relating) }
        guard let latest else {
            return nil
        }
        let participation: Participation =
            switch ownUser {
            case .some(let own) where replies.contains(where: { $0.reply.sender == own }) || rootEvent?.sender == own || mentioned: .yes
            case .some, .none: .no
            }
        return ThreadSummaryValue(
            root: root, room: latest.room, replyCount: Int64(replies.count),
            serverCount: rootEvent?.content.bundled?.thread.value?.count, latest: latest.relating,
            participation: participation, activityCommit: latest.firstCommit)
    }
}

/// A reply placed in the main sequence, with its key.
private struct PlacedReply {
    /// The reply.
    let reply: ThreadReplyRow
    /// Its `OrderKey` bytes.
    let key: [UInt8]
}
