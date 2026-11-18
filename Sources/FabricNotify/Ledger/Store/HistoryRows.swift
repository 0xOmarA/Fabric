internal import FabricCore
package import FabricStore

/// The kind of a stored decision of `notify_history` (PN 1.7.1, CR-W7-19): whether the push rules highlighted the
/// event or only notified for it. The Mentions list and the Dock's Mentions section read the highlight records only
/// (owner decision 16, answer 17); the notify records serve the notification summary.
package enum HistoryKind: Int64, PersistedCode, CaseIterable, Sendable {
    /// The decision carried the `highlight` tweak: a mention of the user, `@room` from a sender allowed to notify the
    /// room, a keyword or any other highlight rule.
    case highlight = 1
    /// The decision notified without the `highlight` tweak.
    case notify = 2
}

/// The ledger's writes of `notify_history`: one record per event the ledger decided to notify for, written in the
/// transaction that decided it, its kind the latest decision's.
enum HistoryStore {
    /// Records that `event` of `room` (in `thread`) was decided with `kind`. The event's ID, its thread root's ID and
    /// its `origin_server_ts` are copied from DC's rows, so the record keeps them after the event is evicted and its
    /// integer released (DC 16). A later decision of the same event (a provisional one replaced, PN 1.7.6) replaces the
    /// kind and keeps the record's place.
    static func record(
        _ event: EventNid, room: RoomNid, roomId: RoomId, thread: EventNid?, kind: HistoryKind, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(
            HistoryWrite.upsert, Parameters(room, event, thread == nil ? ThreadKind.main : .thread, thread?.value, kind),
            effect: CandidateStore.effect(roomId))
    }

    /// Records `event` of `room` (in `thread`) as a highlight found in history (`recordHistoryMentions`), unless the
    /// history has it already: a decision of this device or a record of the server's list keeps its own record.
    static func recordFromHistory(_ event: EventNid, room: RoomNid, roomId: RoomId, thread: EventNid?, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try txn.execute(
            HistoryWrite.insertIfAbsent, Parameters(room, event, thread == nil ? ThreadKind.main : .thread, thread?.value, HistoryKind.highlight),
            effect: CandidateStore.effect(roomId))
    }
}

/// Writes `notify_history`.
enum HistoryWrite: StoreStatement {
    /// Inserts a record, or replaces the kind of the event's record.
    case upsert
    /// Inserts a record, leaving a record of the event alone.
    case insertIfAbsent

    /// Room, event, thread kind and root, kind.
    typealias Bindings = Parameters<RoomNid, EventNid, ThreadKind, Int64?, HistoryKind>

    /// The SQL; the IDs are the interned ones (`event_ref` by primary key), the time the stored event's own (`event` by
    /// primary key).
    var sql: StaticString {
        switch self {
        case .upsert:
            """
            INSERT INTO notify_history (room_nid, event_id, thread_kind, thread_root_id, kind, origin_ts)
            SELECT ?1, r.event_id, ?3, (SELECT t.event_id FROM event_ref AS t WHERE t.event_nid = ?4), ?5, e.origin_ts
            FROM event AS e JOIN event_ref AS r ON r.event_nid = e.event_nid WHERE e.event_nid = ?2
            ON CONFLICT (event_id) DO UPDATE SET kind = excluded.kind
            """
        case .insertIfAbsent:
            """
            INSERT INTO notify_history (room_nid, event_id, thread_kind, thread_root_id, kind, origin_ts)
            SELECT ?1, r.event_id, ?3, (SELECT t.event_id FROM event_ref AS t WHERE t.event_nid = ?4), ?5, e.origin_ts
            FROM event AS e JOIN event_ref AS r ON r.event_nid = e.event_nid WHERE e.event_nid = ?2
            ON CONFLICT (event_id) DO NOTHING
            """
        }
    }
    /// `notify`, reading DC's `event` and `event_ref`.
    var module: SchemaModuleID { .notify }
    /// Per decided event.
    var heat: StatementHeat { .hot }
}

/// Reads whether `notify_history` holds more records of a kind than the prune keeps.
enum HistoryExcessQuery: StoreQuery {
    /// The newest record beyond the kept count, when there is one.
    case beyond

    /// The kind and the kept count.
    typealias Bindings = Parameters<HistoryKind, Int64>
    /// The record.
    typealias Row = Int64

    /// The SQL; walks `notify_history_newest` from the newest.
    var sql: StaticString {
        "SELECT record_id FROM notify_history WHERE kind = ?1 ORDER BY origin_ts DESC, record_id DESC LIMIT 1 OFFSET ?2"
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Reads the oldest records of a kind beyond the kept count.
enum HistoryPruneQuery: StoreQuery {
    /// At most a chunk of them, oldest first.
    case oldest

    /// The kind, the kept count and the chunk.
    typealias Bindings = Parameters<HistoryKind, Int64, Int64>
    /// The record.
    typealias Row = Int64

    /// The SQL; the records beyond the newest `?2` of the kind, oldest first, at most `?3`.
    var sql: StaticString {
        """
        SELECT record_id FROM notify_history WHERE kind = ?1 ORDER BY origin_ts ASC, record_id ASC
        LIMIT min(?3, max(0, (SELECT count(*) FROM notify_history WHERE kind = ?1) - ?2))
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Deletes one history record.
enum HistoryDelete: StoreStatement {
    /// By record.
    case row

    /// The record.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString { "DELETE FROM notify_history WHERE record_id = ?1" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Reads whether `notify_ring_ignored` holds more rows than the prune keeps.
enum IgnoredRingExcessQuery: StoreQuery {
    /// The newest row beyond the kept count, when there is one.
    case beyond

    /// The kept count.
    typealias Bindings = Int64
    /// The invite.
    typealias Row = Int64

    /// The SQL; walks the primary key from the newest invite.
    var sql: StaticString { "SELECT invite_nid FROM notify_ring_ignored ORDER BY invite_nid DESC LIMIT 1 OFFSET ?1" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Reads the oldest suppressed-ring rows beyond the kept count.
enum IgnoredRingPruneQuery: StoreQuery {
    /// At most a chunk of them, oldest invite first.
    case oldest

    /// The kept count and the chunk.
    typealias Bindings = Parameters<Int64, Int64>
    /// The invite.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT invite_nid FROM notify_ring_ignored ORDER BY invite_nid ASC
        LIMIT min(?2, max(0, (SELECT count(*) FROM notify_ring_ignored) - ?1))
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Deletes one suppressed-ring row.
enum IgnoredRingDelete: StoreStatement {
    /// By invite.
    case row

    /// The invite.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString { "DELETE FROM notify_ring_ignored WHERE invite_nid = ?1" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}
