internal import FabricCore
internal import FabricStore
internal import FabricSync

/// The timeline window reads (DC 7.8 "one query per window") run inside presentation's own snapshot.
///
/// DC's `TimelineWindows` reads a window in a reader hop of its own; a timeline update must read the window and
/// the edits, decryptions, reactions, thread summaries and sender names beside it in one hop (PERF-07), so
/// presentation runs the same statements in its snapshot. Main-sequence rows decode through DC's `TimelineRow`, so
/// the column layout, codes and corruption rules are DC's own; every statement is plan-checked by
/// `StatementPlanTests` (lint L11). Like DC's, every window statement leaves out the events of senders in
/// `ignored_user` at read time (DC 9.9 "Ignored users"), and the live end is the newest row a window may show.
nonisolated enum LatestWindowRowsQuery: StoreQuery {
    /// The newest rows of a sequence, newest first.
    case rows

    /// Sequence, limit.
    typealias Bindings = Parameters<SequenceID, Int64>
    /// One row.
    typealias Row = TimelineRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT ti.sequence_id, ti.order_key, ti.kind, ti.event_nid, ti.gap_id, ti.boundary,
               er.event_id, ur.user_id, e.type, e.origin_ts, e.decode, e.redaction, e.raw, g.cause, g.fill
        FROM timeline_item AS ti
        LEFT JOIN event AS e ON e.event_nid = ti.event_nid
        LEFT JOIN event_ref AS er ON er.event_nid = ti.event_nid
        LEFT JOIN user_ref AS ur ON ur.user_nid = e.sender_nid
        LEFT JOIN timeline_gap AS g ON g.gap_id = ti.gap_id
        WHERE ti.sequence_id = ?1
          AND NOT EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = e.sender_nid)
        ORDER BY ti.order_key DESC LIMIT ?2
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs at every timeline update.
    var heat: StatementHeat { .hot }
}

/// Confirmed and local edits that can turn an ordinary message into a gallery candidate.
/// Stay within the current timeline range, with one primary-key probe per item in SQLite.
nonisolated enum GalleryEditsQuery: StoreQuery {
    case inWindow

    typealias Bindings = Parameters<SequenceID, OrderKey, OrderKey>
    typealias Row = EventNid

    var sql: StaticString {
        """
        SELECT ti.event_nid
        FROM timeline_item AS ti
        JOIN event_effective AS f ON f.event_nid = ti.event_nid
        WHERE ti.sequence_id = ?1 AND ti.order_key BETWEEN ?2 AND ?3
          AND (f.edit_nid IS NOT NULL OR f.pending_edit_txn IS NOT NULL)
        """
    }

    var module: SchemaModuleID { .sync }
    var heat: StatementHeat { .hot }
}

/// The rows of a main sequence next to a key.
nonisolated enum WindowRowsQuery: StoreQuery {
    /// The rows before a key, newest first.
    case before
    /// The rows after a key, oldest first.
    case after
    /// The rows from a key on (the key's own row first), oldest first.
    case from

    /// Sequence, key, limit.
    typealias Bindings = Parameters<SequenceID, OrderKey, Int64>
    /// One row.
    typealias Row = TimelineRow

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .before:
            """
            SELECT ti.sequence_id, ti.order_key, ti.kind, ti.event_nid, ti.gap_id, ti.boundary,
                   er.event_id, ur.user_id, e.type, e.origin_ts, e.decode, e.redaction, e.raw, g.cause, g.fill
            FROM timeline_item AS ti
            LEFT JOIN event AS e ON e.event_nid = ti.event_nid
            LEFT JOIN event_ref AS er ON er.event_nid = ti.event_nid
            LEFT JOIN user_ref AS ur ON ur.user_nid = e.sender_nid
            LEFT JOIN timeline_gap AS g ON g.gap_id = ti.gap_id
            WHERE ti.sequence_id = ?1 AND ti.order_key < ?2
              AND NOT EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = e.sender_nid)
            ORDER BY ti.order_key DESC LIMIT ?3
            """
        case .after:
            """
            SELECT ti.sequence_id, ti.order_key, ti.kind, ti.event_nid, ti.gap_id, ti.boundary,
                   er.event_id, ur.user_id, e.type, e.origin_ts, e.decode, e.redaction, e.raw, g.cause, g.fill
            FROM timeline_item AS ti
            LEFT JOIN event AS e ON e.event_nid = ti.event_nid
            LEFT JOIN event_ref AS er ON er.event_nid = ti.event_nid
            LEFT JOIN user_ref AS ur ON ur.user_nid = e.sender_nid
            LEFT JOIN timeline_gap AS g ON g.gap_id = ti.gap_id
            WHERE ti.sequence_id = ?1 AND ti.order_key > ?2
              AND NOT EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = e.sender_nid)
            ORDER BY ti.order_key LIMIT ?3
            """
        case .from:
            """
            SELECT ti.sequence_id, ti.order_key, ti.kind, ti.event_nid, ti.gap_id, ti.boundary,
                   er.event_id, ur.user_id, e.type, e.origin_ts, e.decode, e.redaction, e.raw, g.cause, g.fill
            FROM timeline_item AS ti
            LEFT JOIN event AS e ON e.event_nid = ti.event_nid
            LEFT JOIN event_ref AS er ON er.event_nid = ti.event_nid
            LEFT JOIN user_ref AS ur ON ur.user_nid = e.sender_nid
            LEFT JOIN timeline_gap AS g ON g.gap_id = ti.gap_id
            WHERE ti.sequence_id = ?1 AND ti.order_key >= ?2
              AND NOT EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = e.sender_nid)
            ORDER BY ti.order_key LIMIT ?3
            """
        }
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs at every timeline update.
    var heat: StatementHeat { .hot }
}

/// A room's main sequence and live end.
nonisolated enum TimelinePositionQuery: StoreQuery {
    /// The main sequence of a room (`?1` is the room integer) with the key of its newest item that is not an ignored
    /// sender's event, so a window ending at that item is at the live end.
    case mainOfRoom

    /// A room or event integer.
    typealias Bindings = Int64
    /// The sequence and key.
    typealias Row = SequencePosition

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .mainOfRoom:
            """
            SELECT ts.sequence_id, (SELECT ti.order_key FROM timeline_item AS ti
                                    LEFT JOIN event AS e ON e.event_nid = ti.event_nid
                                    WHERE ti.sequence_id = ts.sequence_id
                                      AND NOT EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = e.sender_nid)
                                    ORDER BY ti.order_key DESC LIMIT 1), m.live_state
            FROM timeline_sequence AS ts JOIN room_meta AS m ON m.room_nid = ts.room_nid
            WHERE ts.room_nid = ?1 AND ts.role = 1
            """
        }
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs at every timeline update.
    var heat: StatementHeat { .hot }
}

/// Where the event of an event-focused window sits (DC 7.5): its sequence and key in any sequence of the window's room,
/// `main` or an island (a `/context` answer, a permalink, a server search result), so a focused window serves from the
/// store wherever the event is placed. An event of another room is not found, so a link naming the wrong room never
/// shows that room's rows.
nonisolated enum FocusPositionQuery: StoreQuery {
    /// The position of an event (`?1` is the event integer) placed in a room's sequence (`?2` is the room integer).
    case ofEventInRoom

    /// The event integer, then the room integer.
    typealias Bindings = Parameters<Int64, Int64>
    /// The sequence and key.
    typealias Row = SequencePosition

    /// The SQL.
    var sql: StaticString {
        """
        SELECT ti.sequence_id, ti.order_key, m.live_state
        FROM timeline_item AS ti
        JOIN timeline_sequence AS ts ON ts.sequence_id = ti.sequence_id
        JOIN room_meta AS m ON m.room_nid = ts.room_nid
        WHERE ti.event_nid = ?1 AND ts.room_nid = ?2
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs when a focused window reads.
    var heat: StatementHeat { .hot }
}

/// The rows of one thread's order (DC 8.5 `thread_item`), with the same event columns as a main window.
nonisolated enum ThreadRowsQuery: StoreQuery {
    /// The newest rows of a thread, newest first.
    case latest

    /// Root integer, limit.
    typealias Bindings = Parameters<Int64, Int64>
    /// One row.
    typealias Row = ThreadRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT t.order_key, t.kind, t.event_nid, t.gap_id,
               er.event_id, ur.user_id, e.type, e.origin_ts, e.decode, e.redaction, e.raw, g.fill
        FROM thread_item AS t
        LEFT JOIN event AS e ON e.event_nid = t.event_nid
        LEFT JOIN event_ref AS er ON er.event_nid = t.event_nid
        LEFT JOIN user_ref AS ur ON ur.user_nid = e.sender_nid
        LEFT JOIN thread_gap AS g ON g.gap_id = t.gap_id
        WHERE t.root_nid = ?1
          AND NOT EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = e.sender_nid)
        ORDER BY t.order_key DESC LIMIT ?2
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs at every thread view update.
    var heat: StatementHeat { .hot }
}

/// The position of a stored reply in the thread being restored.
nonisolated enum ThreadReadingOrder: StoreQuery {
    /// The saved event's position.
    case ofEvent

    /// Thread root and saved event.
    typealias Bindings = Parameters<Int64, EventNid>
    /// The event's order key.
    typealias Row = OrderKey

    /// The SQL.
    var sql: StaticString { "SELECT order_key FROM thread_item WHERE root_nid = ?1 AND event_nid = ?2" }
    /// The thread order lives in sync.
    var module: SchemaModuleID { .sync }
    /// Runs when a saved thread window is read.
    var heat: StatementHeat { .hot }
}

/// The rows of one thread's order on either side of a key (DC 8.5 `thread_item`), for a thread window moved back from
/// its newest rows or forward again: seeks the primary key `(root_nid, order_key)`, so it never walks the thread.
nonisolated enum ThreadWindowRowsQuery: StoreQuery {
    /// The rows before a key, newest first.
    case before
    /// The rows after a key, oldest first.
    case after
    /// The saved row and the ones after it, oldest first.
    case atOrAfter

    /// Root integer, limit, key.
    typealias Bindings = Parameters<Int64, Int64, OrderKey>
    /// One row.
    typealias Row = ThreadRow

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .before:
            """
            SELECT t.order_key, t.kind, t.event_nid, t.gap_id,
                   er.event_id, ur.user_id, e.type, e.origin_ts, e.decode, e.redaction, e.raw, g.fill
            FROM thread_item AS t
            LEFT JOIN event AS e ON e.event_nid = t.event_nid
            LEFT JOIN event_ref AS er ON er.event_nid = t.event_nid
            LEFT JOIN user_ref AS ur ON ur.user_nid = e.sender_nid
            LEFT JOIN thread_gap AS g ON g.gap_id = t.gap_id
            WHERE t.root_nid = ?1 AND t.order_key < ?3
              AND NOT EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = e.sender_nid)
            ORDER BY t.order_key DESC LIMIT ?2
            """
        case .after:
            """
            SELECT t.order_key, t.kind, t.event_nid, t.gap_id,
                   er.event_id, ur.user_id, e.type, e.origin_ts, e.decode, e.redaction, e.raw, g.fill
            FROM thread_item AS t
            LEFT JOIN event AS e ON e.event_nid = t.event_nid
            LEFT JOIN event_ref AS er ON er.event_nid = t.event_nid
            LEFT JOIN user_ref AS ur ON ur.user_nid = e.sender_nid
            LEFT JOIN thread_gap AS g ON g.gap_id = t.gap_id
            WHERE t.root_nid = ?1 AND t.order_key > ?3
              AND NOT EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = e.sender_nid)
            ORDER BY t.order_key ASC LIMIT ?2
            """
        case .atOrAfter:
            """
            SELECT t.order_key, t.kind, t.event_nid, t.gap_id,
                   er.event_id, ur.user_id, e.type, e.origin_ts, e.decode, e.redaction, e.raw, g.fill
            FROM thread_item AS t
            LEFT JOIN event AS e ON e.event_nid = t.event_nid
            LEFT JOIN event_ref AS er ON er.event_nid = t.event_nid
            LEFT JOIN user_ref AS ur ON ur.user_nid = e.sender_nid
            LEFT JOIN thread_gap AS g ON g.gap_id = t.gap_id
            WHERE t.root_nid = ?1 AND t.order_key >= ?3
              AND NOT EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = e.sender_nid)
            ORDER BY t.order_key ASC LIMIT ?2
            """
        }
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs at every update of a thread view moved back from its newest rows.
    var heat: StatementHeat { .hot }
}

/// A sequence, its newest key and the room's live state.
nonisolated struct SequencePosition: SQLRowDecodable, Sendable {
    /// The sequence.
    let sequence: SequenceID
    /// The key: the event's, or the sequence's newest shown item's (absent when the sequence shows nothing).
    let order: OrderKey?
    /// Whether the room's live end follows the stream.
    let live: LiveState

    /// Decodes `sequence_id, order_key, live_state`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        sequence = try row.sequenceID(0)
        order = try row.optionalBlob(1).map { _ throws(StoreFailure) in try row.orderKey(1) }
        live = try row.code(LiveState.self, 2)
    }
}

/// One row of a thread's order.
nonisolated struct ThreadRow: SQLRowDecodable, Sendable {
    /// The row's key in the thread.
    let order: OrderKey
    /// What the row holds.
    let content: ThreadRowContent

    /// Decodes the thread window columns; an event row whose event or sender is missing is `corruptRow`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        order = try row.orderKey(0)
        switch try row.optionalInt64(2) {
        case .some:
            let nid = try row.eventNid(2)
            let texts = ThreadRowTexts(id: try row.text(4), sender: try row.text(5), type: try row.text(6))
            guard let id = try? EventId(texts.id) else {
                throw row.failure(4, .outOfRange)
            }
            guard let sender = try? UserId(texts.sender) else {
                throw row.failure(5, .outOfRange)
            }
            guard let type = try? EventType(texts.type) else {
                throw row.failure(6, .outOfRange)
            }
            content = .event(
                ThreadEventColumns(
                    id: id, nid: nid, sender: sender, type: type, originTimestamp: ServerInstant(milliseconds: try row.int64(7)),
                    decode: try row.code(DecodeOutcome.self, 8), redaction: try row.code(RedactionState.self, 9), raw: try row.blob(10)))
        case .none:
            content = .gap(try row.threadGapID(3), try row.code(GapFill.self, 11))
        }
    }
}

/// What a thread row holds.
nonisolated enum ThreadRowContent: Sendable {
    /// An event.
    case event(ThreadEventColumns)
    /// A thread gap and its fill state.
    case gap(ThreadGapID, GapFill)
}

/// The event columns of a thread row.
nonisolated struct ThreadEventColumns: Sendable {
    /// The event ID.
    let id: EventId
    /// Its integer.
    let nid: EventNid
    /// The sender.
    let sender: UserId
    /// The outer type.
    let type: EventType
    /// `origin_server_ts`, display only.
    let originTimestamp: ServerInstant
    /// How far the envelope decoded.
    let decode: DecodeOutcome
    /// Whether `raw` is the redacted form.
    let redaction: RedactionState
    /// The stored bytes.
    let raw: [UInt8]
}

/// The identifier texts of a thread row before they are validated.
nonisolated private struct ThreadRowTexts {
    /// The event ID text.
    let id: String
    /// The sender text.
    let sender: String
    /// The type text.
    let type: String
}

/// One stored envelope.
nonisolated struct StoredEnvelope: Sendable {
    /// The outer type.
    let type: EventType
    /// How far it decoded.
    let decode: DecodeOutcome
    /// Whether it is redacted.
    let redaction: RedactionState
    /// The bytes.
    let raw: [UInt8]

    /// An envelope from its columns.
    init(type: EventType, decode: DecodeOutcome, redaction: RedactionState, raw: [UInt8]) {
        self.type = type
        self.decode = decode
        self.redaction = redaction
        self.raw = raw
    }
}

/// A referenced event's envelope with its sender and timestamp (DC 8.5, 8.6): a reply's stored target, a thread's
/// stored root or an edit's envelope, read by integer in the view's own snapshot, and whether the account blocked its
/// sender (`ignored_user`, DC 9.9), whose rows the timeline hides and whose words a quote never shows.
nonisolated enum ReferencedEventQuery: StoreQuery {
    /// One event.
    case byNid

    /// The event integer.
    typealias Bindings = Int64
    /// The event's columns.
    typealias Row = ReferencedEventRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT ur.user_id, e.origin_ts, e.type, e.decode, e.redaction, e.raw,
          EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = e.sender_nid)
        FROM event AS e
        JOIN user_ref AS ur ON ur.user_nid = e.sender_nid
        WHERE e.event_nid = ?1
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per reply row and per edited row of a timeline update, and per root of a thread-list update.
    var heat: StatementHeat { .hot }
}

/// A referenced event's columns.
nonisolated struct ReferencedEventRow: SQLRowDecodable, Sendable {
    /// The sender.
    let sender: UserId
    /// `origin_server_ts`, display only.
    let timestamp: ServerInstant
    /// The envelope.
    let envelope: StoredEnvelope
    /// Whether the account blocked the sender.
    let blocked: Bool

    /// Decodes `user_id, origin_ts, type, decode, redaction, raw, blocked`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let sender = try? UserId(try row.text(0)) else {
            throw row.failure(0, .outOfRange)
        }
        self.sender = sender
        timestamp = ServerInstant(milliseconds: try row.int64(1))
        guard let type = try? EventType(try row.text(2)) else {
            throw row.failure(2, .outOfRange)
        }
        envelope = StoredEnvelope(
            type: type, decode: try row.code(DecodeOutcome.self, 3), redaction: try row.code(RedactionState.self, 4), raw: try row.blob(5))
        blocked = try row.int64(6) != 0
    }

    /// The common event columns of the event `id`.
    func columns(of id: EventId) -> EventColumns {
        EventColumns(
            id: id, sender: sender, type: envelope.type, timestamp: timestamp, decode: envelope.decode, redaction: envelope.redaction,
            raw: envelope.raw)
    }
}
