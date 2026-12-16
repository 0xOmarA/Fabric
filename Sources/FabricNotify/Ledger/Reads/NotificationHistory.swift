package import FabricCore
package import FabricStore
internal import FabricSync

/// One account's bounded highlight history. Pruning a notification leaves its highlight intact.
/// Redacted events and rooms queued for deletion still occupy retention space but must never
/// appear in search results.
package enum NotificationHistory {
    /// Search covers the same number of highlights as the ledger retains.
    private static let retainedPerKind = LedgerRetention.counted.recordsPerKind

    /// The matching IDs and the extent of retained history in the same snapshot.
    package static func searchHighlights(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> MentionHistoryWindow {
        let records = try highlights(in: snapshot)
        let retained = try snapshot.query(HistoryMentionFloorQuery.every, retainedPerKind).first
        return MentionHistoryWindow(eventIDs: records.map(\.event), oldest: retained?.oldest, full: retained?.count == retainedPerKind)
    }

    /// Validated highlights in descending timestamp and recording order, without resolving each room.
    static func highlights(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [StoredHistoryRecord] {
        try snapshot.query(HistoryHighlightsQuery.every, Parameters(Int64.max, Int64.max, retainedPerKind, CompactionJob.name.rawValue))
    }
}

/// A validated highlight. Keep reading every column to surface malformed history.
struct StoredHistoryRecord: Sendable, SQLRowDecodable {
    /// The room.
    let room: RoomNid
    /// The event, by ID: its integer may be released since (DC 16).
    let event: EventId
    /// The thread root, for a thread reply.
    let threadRoot: EventId?

    /// Decodes `record_id, room_nid, event_id, thread_kind, thread_root_id, kind, origin_ts`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        _ = try row.int64(0)
        room = try row.roomNid(1)
        event = try Self.eventId(row.text(2), column: 2, of: row)
        switch (try row.code(ThreadKind.self, 3), try row.optionalText(4)) {
        case (.main, nil): threadRoot = nil
        case (.thread, let root?): threadRoot = try Self.eventId(root, column: 4, of: row)
        default: throw row.failure(4, .outOfRange)
        }
        _ = try row.code(HistoryKind.self, 5)
        _ = try row.int64(6)
    }

    /// The event ID stored in `column`; a malformed one is a corrupt row (the ledger stored an interned ID).
    private static func eventId(_ text: String, column: Int32, of row: borrowing RowCursor) throws(StoreFailure) -> EventId {
        do {
            return try EventId(text)
        } catch {
            throw row.failure(column, .outOfRange)
        }
    }
}

/// Reads highlight records of every room newest first, after a cursor, leaving out records whose event was redacted
/// and records of a forgotten room waiting for deletion.
/// Reads DC's `event_ref` and `event`.
private enum HistoryHighlightsQuery: StoreQuery, NotifyStatement {
    /// In every room.
    case every

    /// The cursor's time and record, the limit, and the compaction job's name.
    typealias Bindings = Parameters<Int64, Int64, Int64, String>
    /// One record.
    typealias Row = StoredHistoryRecord

    /// The SQL; walks `notify_history_newest` from the cursor, DC's `event_ref` by its unique ID and `event` by primary
    /// key for the redaction, and `room_ref` and `job_mark` by primary key for the forget.
    var sql: StaticString {
        """
        SELECT h.record_id, h.room_nid, h.event_id, h.thread_kind, h.thread_root_id, h.kind, h.origin_ts
        FROM notify_history AS h LEFT JOIN event_ref AS r ON r.event_id = h.event_id LEFT JOIN event AS e ON e.event_nid = r.event_nid
        WHERE h.kind = 1 AND (h.origin_ts < ?1 OR (h.origin_ts = ?1 AND h.record_id < ?2)) AND coalesce(e.redaction, 1) <> 2
          AND NOT EXISTS (
            SELECT 1 FROM room_ref AS f JOIN job_mark AS m ON m.job = ?4 AND m.item = CAST(f.room_id AS BLOB) WHERE f.room_nid = h.room_nid)
        ORDER BY h.origin_ts DESC, h.record_id DESC LIMIT ?3
        """
    }
}

/// The part of the account's mention history available to a search in one snapshot.
package struct MentionHistoryWindow: Sendable {
    /// The event IDs available to mention search.
    package let eventIDs: [EventId]
    /// The oldest retained event's timestamp in milliseconds.
    package let oldest: Int64?
    /// Whether the window holds the full normal retention limit.
    package let full: Bool
}

/// The time range of the ledger itself, including redacted entries that still take up retention space.
private enum HistoryMentionFloorQuery: StoreQuery, NotifyStatement {
    /// The newest retained highlights.
    case every

    /// The retention limit.
    typealias Bindings = Int64

    /// The time and density of the retained window.
    typealias Row = HistoryMentionFloor

    /// The oldest time among the bounded window.
    var sql: StaticString {
        """
        SELECT min(origin_ts), count(*) FROM (
            SELECT origin_ts FROM notify_history WHERE kind = 1 ORDER BY origin_ts DESC LIMIT ?1
        )
        """
    }
}

/// The range of the retained ledger before hiding records that cannot be opened.
private struct HistoryMentionFloor: Sendable, SQLRowDecodable {
    /// The oldest retained highlight's timestamp.
    let oldest: Int64?
    /// The number of highlights that occupy the retained window.
    let count: Int64

    /// Reads the two aggregate columns.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        oldest = try row.optionalInt64(0)
        count = try row.int64(1)
    }
}
