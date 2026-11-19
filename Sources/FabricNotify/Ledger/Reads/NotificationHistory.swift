package import FabricCore
internal import FabricJSON
package import FabricStore
package import FabricSync

/// The reads of the stored, bounded history of highlight and notify decisions (PN 1.7.1 `notify_history`, CR-W7-19;
/// owner decision 16, answer 17): the Mentions list (W14.4) and the Dock's Mentions section (W14.14) list the highlight
/// records only, newest first, each able to open its message.
///
/// The ledger writes a record for every event it decided to notify for, in the transaction that decided it, whatever
/// became of the notification (shown, summarised, suppressed because the conversation was in front, read on another
/// device first, too old, or delivery off), in every room including encrypted ones once the event decrypted. Each
/// account's store holds its own history; a surface listing every account merges the accounts' reads by time. A record
/// whose event was redacted since is never returned, nor one of a room the user forgot whose deletion waits (its
/// compaction mark, DC 16 "Forgotten rooms"): the room's records go only after its events. The newest 5,000 records of
/// each kind are kept (`retainedPerKind`), fewer under a smaller store budget (`LedgerRetention`), so the list does not
/// lose a mention when its notification is pruned.
///
/// ```swift
/// let page = try NotificationHistory.highlights(.every, page: HistoryPage(limit: limit, after: nil), in: snapshot)
/// let dock = try NotificationHistory.conversationsWithHighlights(limit: five, in: snapshot)
/// ```
package enum NotificationHistory {
    /// The records of each kind `notify.prune` keeps.
    package static let retainedPerKind: Int64 = LedgerRetention.counted.recordsPerKind

    /// The job whose marks name the forgotten rooms waiting for deletion.
    private static let forgottenMarks = CompactionJob.name.rawValue

    /// The exact event IDs the Mentions tab can show, with the oldest retained timestamp and whether pruning has
    /// reached the normal limit. Reads at most the ledger's limit without resolving each record's room.
    package static func searchHighlights(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> MentionHistoryWindow {
        let records = try snapshot.query(
            HistoryHighlightsQuery.every, Parameters(Int64.max, Int64.max, retainedPerKind, forgottenMarks))
        let retained = try snapshot.query(HistoryMentionFloorQuery.every, retainedPerKind).first
        return MentionHistoryWindow(
            eventIDs: records.map(\.event), oldest: retained?.oldest, full: retained?.count == retainedPerKind)
    }

    /// The highlight records of `rooms`, newest first (the event's `origin_server_ts`, then the order of recording),
    /// one page at a time.
    package static func highlights(_ rooms: HistoryRooms, page: HistoryPage, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> [HistoryRecord]
    {
        let start = page.after ?? HistoryCursor(time: Int64.max, record: Int64.max)
        let stored: [StoredHistoryRecord]
        switch rooms {
        case .every:
            stored = try snapshot.query(
                HistoryHighlightsQuery.every, Parameters(start.time, start.record, Int64(page.limit.value), forgottenMarks))
        case .only(let chosen):
            var nids: [Int64] = []
            for room in chosen.sorted(by: { $0.rawValue < $1.rawValue }) {
                if case .interned(let nid) = try snapshot.lookup(room) {
                    nids.append(nid.value)
                }
            }
            guard !nids.isEmpty else {
                return []
            }
            stored = try snapshot.query(
                HistoryRoomHighlightsQuery.rooms,
                Parameters(start.time, start.record, Int64(page.limit.value), RoomNidSet(nids), forgottenMarks))
        }
        var records: [HistoryRecord] = []
        records.reserveCapacity(stored.count)
        for row in stored {
            guard case .interned(let room) = try snapshot.identifier(of: row.room) else {
                continue
            }
            let thread: ThreadSelection =
                switch row.threadRoot {
                case .none: .main
                case .some(let root): .thread(root: root)
                }
            records.append(
                HistoryRecord(
                    room: room, event: row.event, thread: thread, time: ServerInstant(milliseconds: row.time), kind: row.kind,
                    cursor: HistoryCursor(time: row.time, record: row.record)))
        }
        return records
    }

    /// The conversations with highlight records, the one with the newest highlight first, at most `limit` (the Dock's
    /// Mentions section shows five, DESIGN 3.28).
    package static func conversationsWithHighlights(limit: PageLimit, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> [HistoryConversation]
    {
        var conversations: [HistoryConversation] = []
        for row in try snapshot.query(HistoryConversationsQuery.newest, Parameters(Int64(limit.value), forgottenMarks)) {
            guard case .interned(let room) = try snapshot.identifier(of: row.room) else {
                continue
            }
            conversations.append(HistoryConversation(room: room, latest: ServerInstant(milliseconds: row.latest)))
        }
        return conversations
    }

    /// Whether `rooms` hold encrypted history this Mac cannot read yet, so their mentions may be missing from the highlight
    /// records (DESIGN.md 3.5.6 "Older mentions"): a joined, listed, encrypted conversation whose main timeline still has a
    /// gap (messages not loaded here) or holds a message not decrypted here. A server never lists a mention inside an
    /// encrypted message, so only reading the message on this Mac finds it (`recordHistoryMentions`).
    package static func encryptedHistory(_ rooms: HistoryRooms, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> EncryptedHistory {
        let found: [Int64]
        switch rooms {
        case .every:
            found = try snapshot.query(UnreadEncryptedHistoryQuery.every, NoBindings())
        case .only(let chosen):
            var nids: [Int64] = []
            for room in chosen.sorted(by: { $0.rawValue < $1.rawValue }) {
                if case .interned(let nid) = try snapshot.lookup(room) {
                    nids.append(nid.value)
                }
            }
            guard !nids.isEmpty else {
                return .readable
            }
            found = try snapshot.query(UnreadEncryptedHistoryOfRoomsQuery.rooms, RoomNidSet(nids))
        }
        return found.isEmpty ? .readable : .notReadableYet
    }
}

/// Whether a set of conversations holds encrypted history this Mac cannot read yet.
package enum EncryptedHistory: Sendable, Equatable {
    /// Every encrypted conversation's history is stored and decrypted here, back to its start.
    case readable
    /// An encrypted conversation has messages not loaded here, or not decrypted here.
    case notReadableYet
}

/// Which conversations a history read covers.
package enum HistoryRooms: Sendable, Equatable {
    /// Every conversation of the account.
    case every
    /// These conversations only (a space's, for the Mentions list narrowed to the current scope).
    case only(Set<RoomId>)
}

/// One page of a newest-first history read.
package struct HistoryPage: Sendable, Hashable {
    /// The most records.
    package let limit: PageLimit
    /// The cursor of the last record of the previous page, `nil` for the newest page.
    package let after: HistoryCursor?

    /// A page from its parts.
    package init(limit: PageLimit, after: HistoryCursor?) {
        self.limit = limit
        self.after = after
    }
}

/// Where a record sits in the newest-first order: its event's time, then the order of recording.
package struct HistoryCursor: Sendable, Hashable {
    /// The event's `origin_server_ts` in milliseconds.
    let time: Int64
    /// The record's number.
    let record: Int64
}

/// One record of the history, enough to open its message (a permalink focus, `Destination.event`).
package struct HistoryRecord: Sendable, Hashable {
    /// The conversation.
    package let room: RoomId
    /// The message.
    package let event: EventId
    /// The timeline that holds it: the main timeline, or the thread of a thread reply.
    package let thread: ThreadSelection
    /// The event's `origin_server_ts`.
    package let time: ServerInstant
    /// Whether it highlighted or only notified.
    package let kind: HistoryKind
    /// Its place, for the next page.
    package let cursor: HistoryCursor
}

/// A conversation with highlight records, with the time of its newest one.
package struct HistoryConversation: Sendable, Hashable {
    /// The conversation.
    package let room: RoomId
    /// The `origin_server_ts` of its newest highlight.
    package let latest: ServerInstant
}

/// A stored history row.
struct StoredHistoryRecord: Sendable, SQLRowDecodable {
    /// The record's number.
    let record: Int64
    /// The room.
    let room: RoomNid
    /// The event, by ID: its integer may be released since (DC 16).
    let event: EventId
    /// The thread root, for a thread reply.
    let threadRoot: EventId?
    /// The kind.
    let kind: HistoryKind
    /// The event's time.
    let time: Int64

    /// Decodes `record_id, room_nid, event_id, thread_kind, thread_root_id, kind, origin_ts`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        record = try row.int64(0)
        room = try row.roomNid(1)
        event = try Self.eventId(row.text(2), column: 2, of: row)
        switch (try row.code(ThreadKind.self, 3), try row.optionalText(4)) {
        case (.main, nil): threadRoot = nil
        case (.thread, let root?): threadRoot = try Self.eventId(root, column: 4, of: row)
        default: throw row.failure(4, .outOfRange)
        }
        kind = try row.code(HistoryKind.self, 5)
        time = try row.int64(6)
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

/// A conversation's newest highlight.
struct StoredHistoryConversation: Sendable, SQLRowDecodable {
    /// The room.
    let room: RoomNid
    /// The newest highlight's time.
    let latest: Int64

    /// Decodes `room_nid, latest`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.roomNid(0)
        latest = try row.int64(1)
    }
}

/// A set of room integers bound as one JSON array, which `json_each` reads back.
struct RoomNidSet: SQLBindable {
    /// The integers.
    private let nids: [Int64]

    /// The bindings of `nids`.
    init(_ nids: [Int64]) {
        self.nids = nids
    }

    /// Binds the JSON text.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        let array = JSONValue.array(nids.map { .number(JSONNumber($0)) })
        try String(decoding: array.encoded(), as: UTF8.self).bind(to: &cursor)
    }
}

/// Reads highlight records of every room newest first, after a cursor, leaving out records whose event was redacted
/// and records of a forgotten room waiting for deletion.
enum HistoryHighlightsQuery: StoreQuery {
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
    /// `notify`, reading DC's `event_ref` and `event`.
    var module: SchemaModuleID { .notify }
}

/// Reads highlight records of chosen rooms newest first, after a cursor, leaving out records whose event was redacted
/// and records of a forgotten room waiting for deletion.
enum HistoryRoomHighlightsQuery: StoreQuery {
    /// In the rooms of a JSON array.
    case rooms

    /// The cursor's time and record, the limit, the rooms, and the compaction job's name.
    typealias Bindings = Parameters<Int64, Int64, Int64, RoomNidSet, String>
    /// One record.
    typealias Row = StoredHistoryRecord

    /// The SQL; walks `notify_history_room` per room from the cursor, DC's `event_ref` and `event` by key, and
    /// `room_ref` and `job_mark` by primary key for the forget.
    var sql: StaticString {
        """
        SELECT h.record_id, h.room_nid, h.event_id, h.thread_kind, h.thread_root_id, h.kind, h.origin_ts
        FROM notify_history AS h LEFT JOIN event_ref AS r ON r.event_id = h.event_id LEFT JOIN event AS e ON e.event_nid = r.event_nid
        WHERE h.kind = 1 AND h.room_nid IN (SELECT value FROM json_each(?4))
          AND (h.origin_ts < ?1 OR (h.origin_ts = ?1 AND h.record_id < ?2)) AND coalesce(e.redaction, 1) <> 2
          AND NOT EXISTS (
            SELECT 1 FROM room_ref AS f JOIN job_mark AS m ON m.job = ?5 AND m.item = CAST(f.room_id AS BLOB) WHERE f.room_nid = h.room_nid)
        ORDER BY h.origin_ts DESC, h.record_id DESC LIMIT ?3
        """
    }
    /// `notify`, reading DC's `event_ref` and `event`.
    var module: SchemaModuleID { .notify }
}

/// Reads the conversations with highlight records by their newest highlight.
enum HistoryConversationsQuery: StoreQuery {
    /// The newest first, at most a count.
    case newest

    /// The limit and the compaction job's name.
    typealias Bindings = Parameters<Int64, String>
    /// One conversation.
    typealias Row = StoredHistoryConversation

    /// The SQL; at most `retainedPerKind` highlight records are grouped, and a forgotten room waiting for deletion is
    /// left out (`room_ref` and `job_mark` by primary key, once per conversation).
    var sql: StaticString {
        """
        SELECT h.room_nid, max(h.origin_ts) AS latest FROM notify_history AS h
        LEFT JOIN event_ref AS r ON r.event_id = h.event_id LEFT JOIN event AS e ON e.event_nid = r.event_nid
        WHERE h.kind = 1 AND coalesce(e.redaction, 1) <> 2
        GROUP BY h.room_nid
        HAVING NOT EXISTS (
          SELECT 1 FROM room_ref AS f JOIN job_mark AS m ON m.job = ?2 AND m.item = CAST(f.room_id AS BLOB) WHERE f.room_nid = h.room_nid)
        ORDER BY latest DESC, max(h.record_id) DESC LIMIT ?1
        """
    }
    /// `notify`, reading DC's `event_ref` and `event`.
    var module: SchemaModuleID { .notify }
}

/// Reads whether a joined, listed, encrypted conversation has a gap in its main timeline or an undecryptable message.
enum UnreadEncryptedHistoryQuery: StoreQuery {
    /// Over every conversation.
    case every

    /// None.
    typealias Bindings = NoBindings
    /// A conversation that has some, when one does.
    typealias Row = Int64

    /// The SQL; a gap by `timeline_sequence_main` and `timeline_gap_sequence` per encrypted listed room, stopping at the
    /// first; otherwise the undecryptable index walked until one row lies in a joined listed room.
    var sql: StaticString {
        """
        SELECT l.room_nid FROM room_list_entry AS l
        JOIN room_meta AS m ON m.room_nid = l.room_nid AND m.own_membership = 1
        JOIN room_encryption AS c ON c.room_nid = l.room_nid AND c.state = 2
        WHERE EXISTS (
          SELECT 1 FROM timeline_sequence AS s JOIN timeline_gap AS g ON g.sequence_id = s.sequence_id
          WHERE s.room_nid = l.room_nid AND s.role = 1)
        UNION ALL
        SELECT u.room_nid FROM undecryptable AS u
        JOIN room_list_entry AS l ON l.room_nid = u.room_nid
        JOIN room_meta AS m ON m.room_nid = u.room_nid AND m.own_membership = 1
        LIMIT 1
        """
    }
    /// `notify`, reading DC's room, list and timeline tables and EI's `undecryptable`.
    var module: SchemaModuleID { .notify }
}

/// Reads whether one of a set of joined, listed, encrypted conversations has a gap in its main timeline or an
/// undecryptable message.
enum UnreadEncryptedHistoryOfRoomsQuery: StoreQuery {
    /// Over the set.
    case rooms

    /// The conversations as a JSON array of integers.
    typealias Bindings = RoomNidSet
    /// A conversation that has some, when one does.
    typealias Row = Int64

    /// The SQL; as `UnreadEncryptedHistoryQuery`'s, narrowed to the chosen rooms.
    var sql: StaticString {
        """
        SELECT l.room_nid FROM room_list_entry AS l
        JOIN room_meta AS m ON m.room_nid = l.room_nid AND m.own_membership = 1
        JOIN room_encryption AS c ON c.room_nid = l.room_nid AND c.state = 2
        WHERE l.room_nid IN (SELECT value FROM json_each(?1))
          AND EXISTS (
            SELECT 1 FROM timeline_sequence AS s JOIN timeline_gap AS g ON g.sequence_id = s.sequence_id
            WHERE s.room_nid = l.room_nid AND s.role = 1)
        UNION ALL
        SELECT u.room_nid FROM undecryptable AS u
        JOIN room_list_entry AS l ON l.room_nid = u.room_nid
        JOIN room_meta AS m ON m.room_nid = u.room_nid AND m.own_membership = 1
        WHERE u.room_nid IN (SELECT value FROM json_each(?1))
        LIMIT 1
        """
    }
    /// `notify`, reading DC's room, list and timeline tables and EI's `undecryptable`.
    var module: SchemaModuleID { .notify }
}


/// The part of the account's mention history available to a search in one snapshot.
package struct MentionHistoryWindow: Sendable {
    /// The event IDs available to the Mentions tab.
    package let eventIDs: [EventId]
    /// The oldest retained event's timestamp in milliseconds.
    package let oldest: Int64?
    /// Whether the window holds the full normal retention limit.
    package let full: Bool
}

/// The time range of the ledger itself, including redacted entries that still take up retention space.
private enum HistoryMentionFloorQuery: StoreQuery {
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

    /// The notification ledger's tables.
    var module: SchemaModuleID { .notify }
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
