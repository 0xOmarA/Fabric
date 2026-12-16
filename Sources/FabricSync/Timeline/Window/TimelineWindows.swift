package import FabricCore
package import FabricStore

/// Reads timeline windows on a reader snapshot (DC 7.8): one query for the rows, plus point reads of the
/// live end in the same snapshot, so the rows and their `liveEdge` always describe one store version.
///
/// Any process builds it over its `ReaderPool`; the read never holds a snapshot between calls, and moving the
/// anchor re-queries, so far rows leave memory without leaving the store (timeline mode 13).
///
/// Events whose sender is in `ignored_user` are left out by every window query at read time, and no row changes
/// when the list does (DC 9.9 "Ignored users"): a window holds the requested number of the other rows, its
/// cursors skip the hidden ones, and its live edge is judged by the newest row it may show.
///
/// ```swift
/// let windows = TimelineWindows(reader: RepositoryReader(readers: pool, area: .timeline, migrations: catalog))
/// let read = try await windows.window(room: room, .latest(try WindowRows(TimelineWindow.pageRows)))
/// ```
package struct TimelineWindows: Sendable {
    /// The repository base, for the `timeline` area.
    private let reader: RepositoryReader

    /// Windows read through `reader`.
    package init(reader: RepositoryReader) {
        self.reader = reader
    }

    /// The window `request` names in `room`: only `room`'s rows, so an event placed in another room is `focusNotPlaced`
    /// and a cursor of another room's sequence reads no rows (agent access 4.10: no room-scoped read reaches another room).
    package func window(room: RoomId, _ request: WindowRequest) async throws(StoreFailure) -> RepositoryRead<TimelineWindowRead> {
        try await reader.read { snapshot throws(StoreFailure) in
            try WindowBuilder(room: room).read(request, snapshot)
        }
    }
}

/// Raw window reads shared by the repository and presentation. Presentation reads related data on
/// the same snapshot. Every query excludes ignored senders before applying its limit.
extension ReadTransaction {
    /// Newest first.
    package func latestTimelineRows(in sequence: SequenceID, limit: Int64) throws(StoreFailure) -> [TimelineRow] {
        try query(LatestWindowQuery.rows, Parameters(sequence, limit))
    }

    /// Rows strictly before the cursor, newest first.
    package func timelineRows(before cursor: WindowCursor, limit: Int64) throws(StoreFailure) -> [TimelineRow] {
        try query(CursorWindowQuery.before, Parameters(cursor.sequence, cursor.order, limit))
    }

    /// Rows strictly after the cursor, oldest first.
    package func timelineRows(after cursor: WindowCursor, limit: Int64) throws(StoreFailure) -> [TimelineRow] {
        try query(CursorWindowQuery.after, Parameters(cursor.sequence, cursor.order, limit))
    }

    /// The cursor's row, if present, and the rows after it, oldest first.
    package func timelineRows(from cursor: WindowCursor, limit: Int64) throws(StoreFailure) -> [TimelineRow] {
        try query(CursorWindowQuery.from, Parameters(cursor.sequence, cursor.order, limit))
    }
}

/// Builds one window inside a snapshot.
private struct WindowBuilder {
    /// The room.
    let room: RoomId

    /// The window, or `focusNotPlaced`.
    func read(_ request: WindowRequest, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> TimelineWindowRead {
        guard case .interned(let roomNid) = try snapshot.lookup(room) else {
            return switch request {
            case .around: .focusNotPlaced
            case .latest, .before, .after: .window(TimelineWindow(items: [], liveEdge: .notAtLiveEnd, version: snapshot.version))
            }
        }
        let rows: [TimelineRow]
        switch request {
        case .latest(let count):
            guard let main = try snapshot.query(MainSequenceQuery.ofRoom, roomNid).first?.sequence else {
                return .window(TimelineWindow(items: [], liveEdge: .notAtLiveEnd, version: snapshot.version))
            }
            rows = try snapshot.latestTimelineRows(in: main, limit: Int64(count.count)).reversed()
        case .before(let cursor, let count):
            guard try holds(cursor.sequence, roomNid, snapshot) else {
                return .window(TimelineWindow(items: [], liveEdge: .notAtLiveEnd, version: snapshot.version))
            }
            rows = try snapshot.timelineRows(before: cursor, limit: Int64(count.count)).reversed()
        case .after(let cursor, let count):
            guard try holds(cursor.sequence, roomNid, snapshot) else {
                return .window(TimelineWindow(items: [], liveEdge: .notAtLiveEnd, version: snapshot.version))
            }
            rows = try snapshot.timelineRows(after: cursor, limit: Int64(count.count))
        case .around(let event, let count):
            guard case .interned(let reference) = try snapshot.lookup(event),
                let focus = try snapshot.query(ItemPositionQuery.ofEvent, reference.nid.value).first, try holds(focus.sequence, roomNid, snapshot)
            else {
                return .focusNotPlaced
            }
            let older = Int64(count.count / 2)
            rows = try snapshot.query(
                AroundQuery.rows, Parameters(focus.sequence, focus.order, older, Int64(count.count) - older)
            ).sorted { $0.cursor.order < $1.cursor.order }
        }
        return .window(
            TimelineWindow(items: rows, liveEdge: try liveEdge(of: rows, roomNid: roomNid, snapshot), version: snapshot.version))
    }

    /// Whether `sequence` is one of `roomNid`'s sequences: an event placed in another room is not placed in this one,
    /// and a cursor of another room's sequence reads none of its rows, so no window of one room shows another's.
    private func holds(_ sequence: SequenceID, _ roomNid: RoomNid, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        try !snapshot.query(SequenceRoomQuery.ofRoom, Parameters(sequence, roomNid)).isEmpty
    }

    /// Whether the window's newest row is main's newest shown item (no row a window may show follows it: an
    /// ignored sender's newer event does not move the window off the live end), and what kind of live end that is.
    private func liveEdge(of rows: [TimelineRow], roomNid: RoomNid, _ snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> LiveEdgeState
    {
        guard let newest = rows.last,
            let main = try snapshot.query(MainSequenceQuery.ofRoom, roomNid).first?.sequence, newest.cursor.sequence == main,
            try snapshot.timelineRows(after: newest.cursor, limit: 1).isEmpty
        else {
            return .notAtLiveEnd
        }
        if case .gap(let gap) = newest.content {
            return .gapAtEnd(gap.id)
        }
        switch try snapshot.query(RoomTimelineMetaQuery.ofRoom, roomNid).first?.liveEnd {
        case .continuous: return .continuous
        case .sealed, .none: return .sealed
        }
    }
}

/// Whether a sequence belongs to a room (primary key lookup).
private enum SequenceRoomQuery: StoreQuery {
    /// The sequence, when it is the room's.
    case ofRoom

    /// Sequence, room.
    typealias Bindings = Parameters<SequenceID, RoomNid>
    /// The sequence.
    typealias Row = SequenceRow

    /// The SQL.
    var sql: StaticString { "SELECT sequence_id FROM timeline_sequence WHERE sequence_id = ?1 AND room_nid = ?2" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per window read at a cursor or an event.
    var heat: StatementHeat { .hot }
}

/// The newest rows of a sequence with their event, sender and gap columns (DC 7.8 "one query per window"), without
/// the events of ignored senders (DC 9.9).
private enum LatestWindowQuery: StoreQuery {
    /// Newest first.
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
    /// Runs per timeline opened.
    var heat: StatementHeat { .hot }
}

/// The rows next to a cursor with their event, sender and gap columns, without the events of ignored senders.
private enum CursorWindowQuery: StoreQuery {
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

/// The rows around a focus key in one statement: the newest rows before it and the oldest from it on, without the
/// events of ignored senders.
private enum AroundQuery: StoreQuery {
    /// The rows.
    case rows

    /// Sequence, focus key, rows before, rows from the focus on.
    typealias Bindings = Parameters<SequenceID, OrderKey, Int64, Int64>
    /// One row.
    typealias Row = TimelineRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT * FROM (
            SELECT ti.sequence_id, ti.order_key, ti.kind, ti.event_nid, ti.gap_id, ti.boundary,
                   er.event_id, ur.user_id, e.type, e.origin_ts, e.decode, e.redaction, e.raw, g.cause, g.fill
            FROM timeline_item AS ti
            LEFT JOIN event AS e ON e.event_nid = ti.event_nid
            LEFT JOIN event_ref AS er ON er.event_nid = ti.event_nid
            LEFT JOIN user_ref AS ur ON ur.user_nid = e.sender_nid
            LEFT JOIN timeline_gap AS g ON g.gap_id = ti.gap_id
            WHERE ti.sequence_id = ?1 AND ti.order_key < ?2
              AND NOT EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = e.sender_nid)
            ORDER BY ti.order_key DESC LIMIT ?3)
        UNION ALL
        SELECT * FROM (
            SELECT ti.sequence_id, ti.order_key, ti.kind, ti.event_nid, ti.gap_id, ti.boundary,
                   er.event_id, ur.user_id, e.type, e.origin_ts, e.decode, e.redaction, e.raw, g.cause, g.fill
            FROM timeline_item AS ti
            LEFT JOIN event AS e ON e.event_nid = ti.event_nid
            LEFT JOIN event_ref AS er ON er.event_nid = ti.event_nid
            LEFT JOIN user_ref AS ur ON ur.user_nid = e.sender_nid
            LEFT JOIN timeline_gap AS g ON g.gap_id = ti.gap_id
            WHERE ti.sequence_id = ?1 AND ti.order_key >= ?2
              AND NOT EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = e.sender_nid)
            ORDER BY ti.order_key LIMIT ?4)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per permalink or search hit opened.
    var heat: StatementHeat { .hot }
}

/// Window rows decode from the window queries' columns.
extension TimelineRow: SQLRowDecodable {
    /// Decodes the window columns; an event item whose event, sender or gap row is missing is `corruptRow`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        let sequence = try row.sequenceID(0)
        let order = try row.orderKey(1)
        cursor = WindowCursor(sequence: sequence, order: order)
        switch try SlotContent(row: row, kindColumn: 2) {
        case .event(let nid):
            let event = try TimelineEventRow(row: row, nid: nid)
            id = .event(event.id)
            content = .event(event)
        case .gap(let gap):
            id = .gap(gap)
            content = .gap(TimelineGapRow(id: gap, cause: try row.code(GapCause.self, 13), fill: try row.code(GapFill.self, 14)))
        case .boundary(let boundary):
            id = .boundary(sequence, boundary, order)
            content = .boundary(boundary)
        }
    }
}

/// Event rows decode from the event columns of a window row.
extension TimelineEventRow {
    /// Decodes columns 6 to 12 of a window row.
    fileprivate init(row: borrowing RowCursor, nid: EventNid) throws(StoreFailure) {
        self.nid = nid
        let texts = EventRowTexts(id: try row.text(6), sender: try row.text(7), type: try row.text(8))
        do {
            id = try EventId(texts.id)
        } catch {
            throw row.failure(6, .outOfRange)
        }
        do {
            sender = try UserId(texts.sender)
        } catch {
            throw row.failure(7, .outOfRange)
        }
        do {
            type = try EventType(texts.type)
        } catch {
            throw row.failure(8, .outOfRange)
        }
        originTimestamp = ServerInstant(milliseconds: try row.int64(9))
        decode = try row.code(DecodeOutcome.self, 10)
        redaction = try row.code(RedactionState.self, 11)
        raw = try row.blob(12)
    }
}

/// The identifier texts of an event row, read before they are validated.
private struct EventRowTexts {
    /// `event_ref.event_id`.
    let id: String
    /// `user_ref.user_id` of the sender.
    let sender: String
    /// `event.type`.
    let type: String
}
