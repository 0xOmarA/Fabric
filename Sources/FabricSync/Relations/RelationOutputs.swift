internal import FabricCore
internal import FabricStore

/// Which timeline an event belongs to (DC 8.5, `event_thread`).
enum EventThreadAssignment: Sendable, Hashable {
    /// The main timeline (thread roots included).
    case main
    /// The thread of this root.
    case thread(root: RelationTargetKey)
    /// Inherits from an event that is not stored yet; resolved in the transaction that stores it.
    case unresolved(waitsOn: RelationTargetKey)
}

/// One `event_thread` row.
struct StoredAssignment: Sendable, Equatable {
    /// The event.
    let event: EventNid
    /// Its assignment.
    let assignment: EventThreadAssignment
}

/// One `event_effective` row: the effective content pointer of a stored event (DC 8.3).
struct EffectiveContentValue: Sendable, Equatable {
    /// The event.
    let event: EventNid
    /// The winning valid replacement, when the event is edited and not redacted.
    let edit: EventNid?
    /// The user's queued edit (`outgoing.txn_id`), which wins for display while it exists.
    let pendingEdit: TransactionId?
    /// The number of valid replacements.
    let editCount: Int64
    /// SHA-256 over the event's stored bytes, the edit's stored bytes and the decryption versions of both.
    let contentVersion: [UInt8]
}

/// One `reaction_aggregate` row (DC 8.4).
struct ReactionAggregateValue: Sendable, Equatable {
    /// The annotated event.
    let target: EventNid
    /// The grouping key.
    let key: NormalizedKey
    /// Distinct senders of valid annotations, plus the user's outgoing reaction when the user has no
    /// confirmed one with this key.
    let count: Int64
    /// The user's confirmed annotation with this key (the smallest integer when duplicated), for removal.
    let ownRelating: EventNid?
    /// The user's outgoing reaction with this key, which removal cancels (DC 12.7).
    let ownOutgoing: TransactionId?
    /// The commit at which the key first appeared: the smallest `first_commit` of its annotations, or the
    /// outgoing reaction's `created_commit` when it is the only contribution. Keys display in this order.
    let firstOrder: Int64
}

/// One `thread_summary` row (DC 8.5, 8.9).
struct ThreadSummaryValue: Sendable, Equatable {
    /// The root, stored or not.
    let root: EventNid
    /// The room of the thread.
    let room: RoomNid
    /// Known valid replies, placed or not.
    let replyCount: Int64
    /// `m.thread.count` of the root's stored bundle, when present (a hint, shown only when larger).
    let serverCount: Int64?
    /// The latest reply: by main-sequence order among placed replies, else by `first_commit`.
    let latest: EventNid
    /// Whether the user sent the root or a reply.
    let participation: Participation
    /// The commit that first stored the latest reply; the thread list orders by it among equal reply times.
    let activityCommit: Int64
}

extension StoredAssignment: SQLRowDecodable {
    /// Decodes `event_nid, thread, root_nid, waits_on`; a missing root or waited-on event is `corruptRow`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        event = try RelationColumns.event(row, 0)
        let root = try RelationColumns.optionalEvent(row, 2)
        let waitsOn = try RelationColumns.optionalEvent(row, 3)
        assignment =
            switch (try row.code(ThreadAssignmentKind.self, 1), root, waitsOn) {
            case (.main, _, _): .main
            case (.thread, .some(let root), _): .thread(root: .interned(root))
            case (.thread, .none, _): throw row.failure(2, .missingColumn)
            case (.unresolved, _, .some(let waitsOn)): .unresolved(waitsOn: .interned(waitsOn))
            case (.unresolved, _, .none): throw row.failure(3, .missingColumn)
            }
    }
}

extension EffectiveContentValue: SQLRowDecodable {
    /// Decodes `event_nid, edit_nid, pending_edit_txn, edit_count, content_version`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        event = try RelationColumns.event(row, 0)
        edit = try RelationColumns.optionalEvent(row, 1)
        pendingEdit = try RelationColumns.optionalTransaction(row, 2)
        editCount = try row.int64(3)
        contentVersion = try row.blob(4)
    }
}

extension ReactionAggregateValue: SQLRowDecodable {
    /// Decodes `target_nid, key_norm, count, own_relating_nid, own_txn, first_order`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        target = try RelationColumns.event(row, 0)
        key = NormalizedKey(try row.text(1))
        count = try row.int64(2)
        ownRelating = try RelationColumns.optionalEvent(row, 3)
        ownOutgoing = try RelationColumns.optionalTransaction(row, 4)
        firstOrder = try row.int64(5)
    }
}

extension ThreadSummaryValue: SQLRowDecodable {
    /// Decodes `root_nid, room_nid, reply_count, server_count, latest_nid, participated, activity_commit`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        root = try RelationColumns.event(row, 0)
        room = try RelationColumns.room(row, 1)
        replyCount = try row.int64(2)
        serverCount = try row.optionalInt64(3)
        latest = try RelationColumns.event(row, 4)
        participation = try row.code(Participation.self, 5)
        activityCommit = try row.int64(6)
    }
}

extension RelationColumns {
    /// The transaction ID at `index`, or `nil` for a column whose absence is certain; stored text that is
    /// not a transaction ID is `corruptRow(.outOfRange)`.
    static func optionalTransaction(_ row: borrowing RowCursor, _ index: Int32) throws(StoreFailure)
        -> TransactionId?
    {
        guard let text = try row.optionalText(index) else {
            return nil
        }
        guard let transaction = try? TransactionId(text) else {
            throw row.failure(index, .outOfRange)
        }
        return transaction
    }
}
