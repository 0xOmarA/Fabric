package import FabricCore
package import FabricStore

/// Reads of the relations index's outputs inside a reader snapshot, for repositories (timeline, room list,
/// search, notification bodies) and tests (DC 8, 21.1).
///
/// Each read takes the snapshot of its caller, so a timeline page and the reactions and edits beside it
/// describe one store version. Answers are domain cases: an event the projection has not computed is
/// `notComputed`, never an empty value.
package enum RelationsRead {
    /// The subset of this page known to belong to the main timeline with no edit,
    /// reactions or replies. Uncomputed events still take the full read path. The
    /// answer, like the page, is valid only in the snapshot that supplied it.
    package static func plainMainEvents(among events: [EventNid], in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Set<EventNid> {
        guard !events.isEmpty else { return [] }
        let numbers = "[" + events.map { String($0.value) }.joined(separator: ",") + "]"
        return Set(try snapshot.query(RelationsSQL.mainEvents, Parameters(numbers, ThreadAssignmentKind.main)))
    }

    /// The effective content pointer of `event`.
    package static func effectiveContent(of event: EventId, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> EffectiveContentRead
    {
        guard case .interned(let reference) = try snapshot.lookup(event) else { return .notComputed }
        return try effectiveContent(of: reference.nid, in: snapshot)
    }

    /// The effective content of a row whose storage identity came from this snapshot.
    package static func effectiveContent(of event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> EffectiveContentRead {
        guard let row = try snapshot.query(RelationsSQL.effectiveEvent, event).first else { return .notComputed }
        let edit: EditState =
            switch row.edit {
            case .some(let nid): .edited(by: try eventID(nid, in: snapshot))
            case .none: .unedited
            }
        let pending: QueuedEdit =
            switch row.pendingEdit {
            case .some(let transaction): .queued(transaction)
            case .none: .none
            }
        return .computed(
            EffectiveContent(edit: edit, queuedEdit: pending, editCount: row.editCount, contentVersion: row.contentVersion))
    }

    /// The action needs only the account's own annotation. It never needs display keys,
    /// visible counts, or a sort of everyone else's reactions.
    package static func ownReaction(on event: EventId, grouping: String, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> OwnReaction {
        guard case .interned(let reference) = try snapshot.lookup(event),
              let group = try snapshot.query(RelationsSQL.aggregate, reference.nid).first(where: { $0.key.text == grouping }) else {
            return .none
        }
        guard group.ownRelating != nil || group.ownOutgoing != nil else { return .none }
        let home = try EventHomeQuery.home(of: reference.nid, in: snapshot)
        return try ownReaction(group, removing: OutgoingRedactions.targets(in: home, in: snapshot), home: home, in: snapshot)
    }

    /// Match both identities a withdrawal can name. While sync catches up, the original
    /// annotation and a later one with the same key can both still be in the queue.
    private static func ownReaction(
        _ group: ReactionAggregateValue, removing: Set<SendTarget>, home: RoomNid, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> OwnReaction {
        if let nid = group.ownRelating {
            let event = try eventID(nid, in: snapshot)
            if !removing.contains(.event(event)) { return .confirmed(event) }
        }
        guard let transaction = group.ownOutgoing else { return .none }
        if removing.isEmpty { return .outgoing(transaction) }
        for row in try snapshot.query(OutgoingRelationQuery.ofTarget, group.target.value)
            where row.room == home && row.kind == .reaction && !removing.contains(.pending(row.transaction)) {
            guard case .found(let record) = try OutgoingRows.record(of: row.transaction, in: snapshot) else { continue }
            if case .sent(let event) = record.phase, removing.contains(.event(event)) { continue }
            let content = try OutgoingRows.content(of: record, in: snapshot)
            if ReactionKey.key(ofReaction: content).map(ReactionKey.grouping) == group.key.text {
                return .outgoing(row.transaction)
            }
        }
        return .none
    }

    /// The reaction groups of `event`, in the order their keys first appeared.
    ///
    /// Annotations by senders in `ignored_user` are left out at read time (DC 9.9 "Ignored users"): each group's
    /// stored count, which counts every valid sender once, loses the ignored senders among its annotations, a group
    /// left with no sender and no own reaction is not shown, and the key to display is the first one a shown sender
    /// sent. The stored aggregate never changes when the list does, so unignoring shows the annotations again.
    package static func reactions(on event: EventId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> [ReactionGroup]
    {
        guard case .interned(let reference) = try snapshot.lookup(event) else {
            return []
        }
        return try reactions(on: reference.nid, in: snapshot)
    }

    /// Reactions on a row already located in this snapshot, including the same ignored-sender filtering.
    package static func reactions(on event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [ReactionGroup] {
        let rows = try snapshot.query(RelationsSQL.aggregate, event)
            .sorted { ($0.firstOrder, $0.key) < ($1.firstOrder, $1.key) }
        guard !rows.isEmpty else {
            return []
        }
        let home = try EventHomeQuery.home(of: event, in: snapshot)
        let hidden = Dictionary(
            try snapshot.query(ignoredAnnotationQuery, Parameters(event, home)).map { ($0.key, $0.senders) },
            uniquingKeysWith: +)
        let hasOwn = rows.contains { $0.ownRelating != nil || $0.ownOutgoing != nil }
        let removing = hasOwn ? try OutgoingRedactions.targets(in: home, in: snapshot) : []
        var groups: [ReactionGroup] = []
        for row in rows {
            let own = try ownReaction(row, removing: removing, home: home, in: snapshot)
            let withdrawn = own == .none && (row.ownRelating != nil || row.ownOutgoing != nil)
            let excluded = (hidden[row.key.text] ?? 0) + (withdrawn ? 1 : 0)
            let count = row.count - min(excluded, row.count)
            guard count > 0 || own != .none else {
                continue
            }
            let display = try snapshot.query(displayKeyQuery, Parameters(event, home, row.key.text)).first
            groups.append(ReactionGroup(key: display ?? row.key.text, groupKey: row.key.text, count: count, own: own))
        }
        return groups
    }

    /// The summary of the thread of `root`.
    ///
    /// Replies by senders in `ignored_user` are left out at read time (DC 9.9 "Ignored users", spec "Ignoring users":
    /// clients de-aggregate child events of ignored users): the count loses them, the latest reply and the activity
    /// commit are the newest shown reply's by the summary formula's own order (the greatest main-sequence key among placed
    /// replies, else the greatest first commit and relating event), and a thread left with no shown reply reads
    /// `noReplies`. The server's bundled `m.thread.count` already leaves ignored users out, so it is compared with the
    /// shown count. Participation is unchanged. The stored summary never changes when the list does, so unignoring shows
    /// the replies again; a thread without ignored replies costs one extra probe.
    package static func threadSummary(of root: EventId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> ThreadSummaryRead
    {
        guard case .interned(let reference) = try snapshot.lookup(root) else { return .noReplies }
        return try threadSummary(of: reference.nid, in: snapshot)
    }

    /// The thread summary when the root's storage identity came from this snapshot.
    package static func threadSummary(of root: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ThreadSummaryRead {
        guard let row = try snapshot.query(RelationsSQL.summary, root).first else { return .noReplies }
        var shown = ShownThread(replies: row.replyCount, latest: row.latest, activityCommit: row.activityCommit)
        if let hidden = try snapshot.query(ignoredThreadReplyQuery, Parameters(root, row.room)).first, hidden > 0 {
            var replies: [ThreadReplyInput] = []
            for reply in try snapshot.query(shownThreadReplyQuery, Parameters(root, row.room)) {
                replies.append(ThreadReplyInput(reply: reply, mainPosition: try MainPosition.of(reply.relating, in: snapshot)))
            }
            guard let summary = ThreadSummaryFormula.summary(of: root, replies: replies, rootEvent: nil, ownUser: nil) else {
                return .noReplies
            }
            shown = ShownThread(replies: summary.replyCount, latest: summary.latest, activityCommit: summary.activityCommit)
        }
        // A root's bundled count can predate a redaction. Once the account has
        // the entire thread, the same visible replies determine count and time.
        let count: ThreadReplyCount
        if let server = row.serverCount, server > shown.replies,
            try snapshot.query(completeThreadQuery, Parameters(root, row.room)).isEmpty {
            count = .approximate(atLeast: server)
        } else {
            count = .exact(shown.replies)
        }
        return .summary(
            ThreadSummary(
                replies: count, knownReplies: shown.replies, latest: try eventID(shown.latest, in: snapshot),
                participation: row.participation, activityCommit: shown.activityCommit))
    }

    /// A first screen of replies the room already orders, before the thread has its own history.
    /// Keep these separate from pagination and receipts. A reply known only by its relation is still a useful
    /// preview, but without a position in the conversation it cannot give us an order for the other replies.
    package static func previewReplies(of root: EventId, summary: ThreadSummary, limit: Int, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> [EventId]
    {
        guard limit > 0 else { return [] }
        guard summary.knownReplies > 1, limit > 1, case .interned(let reference) = try snapshot.lookup(root) else {
            return [summary.latest]
        }
        let rows = try snapshot.query(previewReplyQuery, Parameters(reference.nid, Int64(limit)))
        var replies: [EventId] = []
        for row in rows.reversed() {
            replies.append(try eventID(row, in: snapshot))
        }
        return replies.last == summary.latest ? replies : [summary.latest]
    }

    /// The timeline `event` belongs to.
    package static func threadAssignment(of event: EventId, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ThreadAssignmentRead
    {
        guard case .interned(let reference) = try snapshot.lookup(event) else { return .notComputed }
        return try threadAssignment(of: reference.nid, in: snapshot)
    }

    /// The thread assignment of a row already located in this snapshot.
    package static func threadAssignment(of event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ThreadAssignmentRead {
        guard let row = try snapshot.query(RelationsSQL.assignment, event).first else { return .notComputed }
        switch row.assignment {
        case .main: return .main
        case .thread(let root): return .thread(root: try eventID(root, in: snapshot))
        case .unresolved(let waitsOn): return .unresolved(waitsOn: try eventID(waitsOn, in: snapshot))
        }
    }

    /// The relation `event` carries and whether it counts.
    package static func relation(of event: EventId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> RelationRead
    {
        guard case .interned(let reference) = try snapshot.lookup(event),
            let row = try snapshot.query(RelationsSQL.storedRelation, reference.nid).first
        else {
            return .none
        }
        return .relation(
            StoredRelation(rawType: row.rawType, target: try eventID(row.target, in: snapshot), validity: row.validity))
    }

    /// Whether the redacted `event` was a reaction, an edit or a reference, as its relation row says (computed from
    /// `redacted_relation`, `RelationRowValue.removed`): such an event changed another event and shows nothing, not a
    /// deleted message (owner report R19). False for an event that is not redacted, and for one with no record (received
    /// already redacted, or redacted by an older build).
    package static func changedAnother(_ event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard let row = try snapshot.query(RelationsSQL.storedRelation, event).first else {
            return false
        }
        return row.validity == .redacted && RelationRowValue.changesAnotherTypes.contains(row.rawType)
    }

    /// The event ID behind a stored integer; a row naming an integer `event_ref` lacks is `corruptRow`.
    private static func eventID(_ nid: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> EventId {
        guard case .interned(let id) = try snapshot.identifier(of: nid) else {
            throw .corruptRow(RowLocation(module: .sync, column: "event_ref.event_id", defect: .missingColumn))
        }
        return id
    }

    /// The event ID behind a stored target.
    private static func eventID(_ target: RelationTargetKey, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> EventId
    {
        switch target {
        case .interned(let nid): try eventID(nid, in: snapshot)
        case .notInterned(let id): id
        }
    }
}

/// Whether the projection has computed an event's effective content.
package enum EffectiveContentRead: Sendable, Equatable {
    case computed(EffectiveContent)
    /// Not computed: the event is not stored (or its batch has not committed).
    case notComputed
}

/// The effective content pointer of an event.
package struct EffectiveContent: Sendable, Equatable {
    /// Whether a confirmed edit replaces the content.
    package let edit: EditState
    /// The user's queued edit, which wins for display while it exists.
    package let queuedEdit: QueuedEdit
    /// Valid replacements known.
    package let editCount: Int64
    /// The version consumers compare to detect staleness.
    package let contentVersion: [UInt8]
}

/// Whether an event shows edited content.
package enum EditState: Sendable, Equatable {
    /// The original content.
    case unedited
    /// The content of this replacement's `m.new_content`.
    case edited(by: EventId)
}

/// Whether the user has a queued edit of an event.
package enum QueuedEdit: Sendable, Equatable {
    case none
    /// This outgoing edit.
    case queued(TransactionId)
}

/// One reaction key of an event as the timeline shows it.
package struct ReactionGroup: Sendable, Equatable {
    /// The key to display: the first annotation's key as sent, or the grouping key for an outgoing-only
    /// reaction.
    package let key: String
    /// The grouping key (NFC, variation selectors removed).
    package let groupKey: String
    /// Distinct reacting users.
    package let count: Int64
    /// The user's own reaction with this key.
    package let own: OwnReaction

    /// A group from its parts; `RelationsRead` builds them, tests build the groups they expect.
    package init(key: String, groupKey: String, count: Int64, own: OwnReaction) {
        self.key = key
        self.groupKey = groupKey
        self.count = count
        self.own = own
    }
}

/// The user's reaction with one key.
package enum OwnReaction: Sendable, Hashable {
    case none
    /// A confirmed reaction; removing it redacts this event.
    case confirmed(EventId)
    /// An outgoing reaction; removing it cancels this item.
    case outgoing(TransactionId)
}

/// Whether a thread has replies.
package enum ThreadSummaryRead: Sendable, Equatable {
    /// No valid reply is known.
    case noReplies
    case summary(ThreadSummary)
}

package struct ThreadSummary: Sendable, Equatable {
    /// The count to show: the known count, or the server's when it is larger (DC 8.9).
    package let replies: ThreadReplyCount
    /// Valid replies known to this store.
    package let knownReplies: Int64
    /// The latest reply.
    package let latest: EventId
    /// Whether the user sent the root or a reply.
    package let participation: Participation
    /// The commit that first stored the latest reply; the thread list's order among equal reply times.
    package let activityCommit: Int64
}

package enum ThreadReplyCount: Sendable, Equatable {
    /// Every reply is known.
    case exact(Int64)
    /// The server reported more replies than are known; shown as approximate.
    case approximate(atLeast: Int64)
}

/// The timeline an event belongs to.
package enum ThreadAssignmentRead: Sendable, Equatable {
    /// The main timeline.
    case main
    /// The thread of this root.
    case thread(root: EventId)
    /// Waiting for this event to be stored.
    case unresolved(waitsOn: EventId)
    /// Not computed: the event is not stored.
    case notComputed
}

/// The relation an event carries.
package enum RelationRead: Sendable, Equatable {
    /// No typed relation.
    case none
    case relation(StoredRelation)
}

/// One stored relation.
package struct StoredRelation: Sendable, Equatable {
    /// `rel_type` as sent.
    package let rawType: String
    /// The related event.
    package let target: EventId
    /// Whether it counts.
    package let validity: RelationRowValidity
}

/// The key as sent of a target's first valid annotation with one grouping key (hot: per displayed group), among
/// the annotations of the target's home only, the ones its aggregate counts (`AnnotationInputQuery`), so a stale
/// valid row of another room never names the group; an ignored sender's annotation never names it either (DC 9.9).
/// Runs per displayed group.
/// The key.
/// target, its home, grouping key.
private let displayKeyQuery: some StoreQuery<Parameters<EventNid, RoomNid, String>, String> = SyncModule.query(
    """
    SELECT key FROM event_relation
    WHERE target_nid = ?1 AND rel_type = 2 AND validity = 1 AND room_nid = ?2 AND key_norm = ?3
      AND NOT EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = sender_nid)
    ORDER BY relating_nid LIMIT 1
    """
)

/// The distinct ignored senders among a target's counted annotations, per grouping key (hot: per event with reactions
/// in a timeline read): the same rows `AnnotationInputQuery` folds (valid, in the target's home), restricted to
/// senders in `ignored_user`, so subtracting them from the stored count gives the count without them (DC 9.9).
/// Runs per event with reactions in a read.
/// The counts.
/// Target, its home.
/// One grouping key and its ignored senders.
/// Seeks `event_relation_target` and the primary key of `ignored_user`.
private let ignoredAnnotationQuery: some StoreQuery<Parameters<EventNid, RoomNid>, IgnoredAnnotationCount> = SyncModule.query(
    """
    SELECT r.key_norm, COUNT(DISTINCT r.sender_nid) FROM event_relation AS r
    WHERE r.target_nid = ?1 AND r.rel_type = 2 AND r.validity = 1 AND r.room_nid = ?2
      AND EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = r.sender_nid)
    GROUP BY r.key_norm
    """
)

/// What a thread shows once ignored senders' replies are left out (DC 9.9).
private struct ShownThread {
    /// The shown valid replies.
    let replies: Int64
    /// The newest shown reply.
    let latest: EventNid
    /// The commit that first stored it.
    let activityCommit: Int64
}

/// How many of a root's counted thread replies (valid, in the root's home: the rows `ThreadReplyInputQuery` folds) were
/// sent by users in `ignored_user` (hot: per thread root in a timeline or thread-list read; seeks `event_relation_target`
/// and the primary key of `ignored_user`).
/// Runs per thread root in a read.
/// Binds the root, its home.
private let ignoredThreadReplyQuery: some StoreQuery<Parameters<EventNid, RoomNid>, Int64> = SyncModule.query(
    """
    SELECT COUNT(*) FROM event_relation AS r
    WHERE r.target_nid = ?1 AND r.rel_type = 3 AND r.validity = 1 AND r.room_nid = ?2
      AND EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = r.sender_nid)
    """
)

/// A completed thread order covers the current live end and contains no gap.
/// Runs only for roots whose bundled count exceeds their visible count.
/// One row for a complete thread. Binds the root and its home room.
private let completeThreadQuery: some StoreQuery<Parameters<EventNid, RoomNid>, Int64> = SyncModule.query(
    """
    SELECT 1 FROM thread_state AS t
    JOIN room_meta AS m ON m.room_nid = t.room_nid AND m.live_gap_seq = t.room_gap_seq
    WHERE t.root_nid = ?1 AND t.room_nid = ?2 AND m.own_membership = 1
      AND NOT EXISTS (SELECT 1 FROM thread_item AS i WHERE i.root_nid = t.root_nid AND i.kind = 2)
    """
)

/// Scan the replies of this root and look up their main timeline positions, even in a room with a long history.
/// Order by the room's sequence, never by sender clocks. Use the same visibility rules as the thread summary.
private let previewReplyQuery: some StoreQuery<Parameters<EventNid, Int64>, EventNid> = SyncModule.query(
    """
    SELECT r.relating_nid FROM event_relation AS r
    CROSS JOIN timeline_item AS i ON i.event_nid = r.relating_nid
    JOIN timeline_sequence AS s ON s.sequence_id = i.sequence_id AND s.room_nid = r.room_nid AND s.role = 1
    WHERE r.target_nid = ?1 AND r.rel_type = 3 AND r.validity = 1
      AND NOT EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = r.sender_nid)
    ORDER BY i.order_key DESC LIMIT ?2
    """
)

/// A root's counted thread replies whose senders are not ignored, as `ThreadReplyInputQuery` reads them (hot: per thread
/// root with an ignored reply in a read).
/// Runs per thread root with an ignored reply in a read.
/// The replies.
/// Binds the root and its home.
private let shownThreadReplyQuery: some StoreQuery<Parameters<EventNid, RoomNid>, ThreadReplyRow> = SyncModule.query(
    """
    SELECT r.relating_nid, r.room_nid, r.sender_nid, e.first_commit
    FROM event_relation AS r JOIN event AS e ON e.event_nid = r.relating_nid
    WHERE r.target_nid = ?1 AND r.rel_type = 3 AND r.validity = 1 AND r.room_nid = ?2
      AND NOT EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = r.sender_nid)
    """
)

/// The ignored senders of one grouping key.
private struct IgnoredAnnotationCount: SQLRowDecodable, Sendable {
    /// The grouping key.
    let key: String
    /// Distinct ignored senders with a counted annotation under it.
    let senders: Int64

    /// Decodes `key_norm, count`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = try row.text(0)
        senders = try row.int64(1)
    }
}
