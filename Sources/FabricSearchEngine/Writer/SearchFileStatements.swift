internal import FabricCore
internal import FabricStore

/// The writer's statements on the search file (`SearchFileModule`, search engine options 4.3, 4.4). They name the
/// file's tables without a schema, so the same text runs on the file's own connection and on a connection that
/// attaches it.

/// What the writer reads of one stored record.
struct StoredRecordRow: SQLRowDecodable, Sendable {
    /// `doc_id`.
    let key: SearchDocKey
    /// `content_version`.
    let contentVersion: [UInt8]
    /// `kinds`.
    let kinds: SearchMessageKinds
    /// `analysis`.
    let analysis: Int64

    /// Decodes `doc_id, content_version, kinds, analysis`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = SearchDocKey(rawValue: try row.int64(0))
        contentVersion = try row.blob(1)
        kinds = SearchMessageKinds(rawValue: try row.int64(2))
        analysis = try row.int64(3)
    }
}

/// One stored record whole, for rewriting its tokens (a kinds change, a new analysis).
struct FullRecordRow: SQLRowDecodable, Sendable {
    /// The record.
    let record: SearchRecord

    /// Decodes `doc_id, event_id, room_id, sender_id, thread_root_id, kinds, content_version, text`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let event: EventId
        let room: RoomId
        let sender: UserId
        let thread: EventId?
        do {
            event = try EventId(try row.text(1))
        } catch {
            throw row.failure(1, .outOfRange)
        }
        do {
            room = try RoomId(try row.text(2))
        } catch {
            throw row.failure(2, .outOfRange)
        }
        do {
            sender = try UserId(try row.text(3))
        } catch {
            throw row.failure(3, .outOfRange)
        }
        do {
            thread = try row.optionalText(4).map { value throws(IdentifierError) in try EventId(value) }
        } catch {
            throw row.failure(4, .outOfRange)
        }
        record = SearchRecord(
            key: SearchDocKey(rawValue: try row.int64(0)), event: event, room: room, sender: sender, threadRoot: thread,
            kinds: SearchMessageKinds(rawValue: try row.int64(5)), contentVersion: try row.blob(6),
            text: UserText(try row.text(7)))
    }
}

/// Reads one record by its event.
enum RecordByEventQuery: StoreQuery {
    /// By `event_id`.
    case byEvent

    /// The event.
    typealias Bindings = EventId
    /// The record's key and version.
    typealias Row = StoredRecordRow

    /// The SQL.
    var sql: StaticString { "SELECT doc_id, content_version, kinds, analysis FROM search_record WHERE event_id = ?" }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
    /// Once per written message.
    var heat: StatementHeat { .hot }
}

/// Reads one record whole by its event.
enum FullRecordQuery: StoreQuery {
    /// By `event_id`.
    case byEvent
    /// Records of `analysis` other than the given one with keys below the given key, newest first, a chunk at a time
    /// (the background re-analysis, `SearchFormsRefresh`).
    case staleBelow

    /// The event, or `(analysis, key, limit)`.
    typealias Bindings = FullRecordBindings
    /// The record.
    typealias Row = FullRecordRow

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .byEvent:
            """
            SELECT doc_id, event_id, room_id, sender_id, thread_root_id, kinds, content_version, text
            FROM search_record WHERE event_id = ?
            """
        case .staleBelow:
            """
            SELECT doc_id, event_id, room_id, sender_id, thread_root_id, kinds, content_version, text
            FROM search_record WHERE doc_id < ? ORDER BY doc_id DESC LIMIT ?
            """
        }
    }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
    /// Once per kinds change or re-analysed chunk.
    var heat: StatementHeat { .hot }
}

/// The bindings of `FullRecordQuery`.
enum FullRecordBindings: SQLBindable {
    /// One event.
    case event(EventId)
    /// Keys below `key`, at most `limit`.
    case below(SearchDocKey, limit: Int64)

    /// Binds the case's values in statement order.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        switch self {
        case .event(let event):
            try event.bind(to: &cursor)
        case .below(let key, let limit):
            try cursor.bind(key.rawValue)
            try cursor.bind(limit)
        }
    }
}

/// The search record's writes.
enum RecordWrite: StoreStatement {
    /// A new record.
    case insert
    /// A record's content replaced under its key (an edit, a late decryption).
    case replace
    /// A record's kinds.
    case kinds
    /// A record's analysis revision.
    case analysis

    /// Every write's bindings.
    typealias Bindings = RecordWriteBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .insert:
            """
            INSERT INTO search_record
              (doc_id, event_id, room_id, sender_id, thread_root_id, kinds, content_version, text, analysis)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """
        case .replace:
            """
            UPDATE search_record SET room_id = ?, sender_id = ?, thread_root_id = ?, kinds = ?, content_version = ?,
              text = ?, analysis = ? WHERE doc_id = ?
            """
        case .kinds:
            "UPDATE search_record SET kinds = ? WHERE doc_id = ?"
        case .analysis:
            "UPDATE search_record SET analysis = ? WHERE doc_id = ?"
        }
    }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
    /// Once per written message.
    var heat: StatementHeat { .hot }
}

/// The bindings of `RecordWrite`, one case per statement.
enum RecordWriteBindings: SQLBindable {
    /// `insert`: the record at `key` with its text and analysis.
    case insert(SearchRecord, key: SearchDocKey, text: String, analysis: Int64)
    /// `replace`: the record's new content at `key`.
    case replace(SearchRecord, key: SearchDocKey, text: String, analysis: Int64)
    /// `kinds`.
    case kinds(SearchMessageKinds, key: SearchDocKey)
    /// `analysis`.
    case analysis(Int64, key: SearchDocKey)

    /// Binds the case's values in statement order.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        switch self {
        case .insert(let record, let key, let text, let analysis):
            try cursor.bind(key.rawValue)
            try record.event.bind(to: &cursor)
            try record.room.bind(to: &cursor)
            try record.sender.bind(to: &cursor)
            try record.threadRoot.bind(to: &cursor)
            try cursor.bind(record.kinds.rawValue)
            try cursor.bind(record.contentVersion)
            try cursor.bind(text)
            try cursor.bind(analysis)
        case .replace(let record, let key, let text, let analysis):
            try record.room.bind(to: &cursor)
            try record.sender.bind(to: &cursor)
            try record.threadRoot.bind(to: &cursor)
            try cursor.bind(record.kinds.rawValue)
            try cursor.bind(record.contentVersion)
            try cursor.bind(text)
            try cursor.bind(analysis)
            try cursor.bind(key.rawValue)
        case .kinds(let kinds, let key):
            try cursor.bind(kinds.rawValue)
            try cursor.bind(key.rawValue)
        case .analysis(let analysis, let key):
            try cursor.bind(analysis)
            try cursor.bind(key.rawValue)
        }
    }
}

/// Deletes of records.
enum RecordDelete: StoreStatement {
    /// One record by key.
    case byKey
    /// Every record (sign-out).
    case all

    /// The key, or none.
    typealias Bindings = RecordDeleteBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .byKey: "DELETE FROM search_record WHERE doc_id = ?"
        case .all: "DELETE FROM search_record"
        }
    }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
}

/// The bindings of `RecordDelete`.
enum RecordDeleteBindings: SQLBindable {
    /// One key.
    case key(SearchDocKey)
    /// No parameters.
    case none

    /// Binds the key, if any.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        switch self {
        case .key(let key): try cursor.bind(key.rawValue)
        case .none: break
        }
    }
}

/// The keys of one conversation's records, a chunk at a time, for removing a conversation (left, forgotten).
enum RoomRecordKeysQuery: StoreQuery {
    /// Up to `limit` keys of the room.
    case ofRoom

    /// The room and the limit.
    typealias Bindings = Parameters<RoomId, Int64>
    /// A key.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT doc_id FROM search_record WHERE room_id = ? ORDER BY doc_id LIMIT ?" }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
    /// Once per removed chunk.
    var heat: StatementHeat { .hot }
}

/// Key allocation: whether a key is taken, and the first free tie of a millisecond (DC 14.3, as `DocumentKeys` for
/// the blind index).
enum RecordKeyQuery: StoreQuery {
    /// 1 when the key is taken.
    case taken
    /// The first free key after a taken key inside `[first, last]`.
    case firstGap

    /// The key, or the millisecond's first and last keys.
    typealias Bindings = RecordKeyBindings
    /// A key or a flag.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .taken:
            "SELECT 1 FROM search_record WHERE doc_id = ?"
        case .firstGap:
            """
            SELECT r.doc_id + 1 FROM search_record AS r
            WHERE r.doc_id BETWEEN ?1 AND ?2 - 1
              AND NOT EXISTS (SELECT 1 FROM search_record AS n WHERE n.doc_id = r.doc_id + 1)
            ORDER BY r.doc_id LIMIT 1
            """
        }
    }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
    /// Once per new record.
    var heat: StatementHeat { .hot }
}

/// The bindings of `RecordKeyQuery`.
enum RecordKeyBindings: SQLBindable {
    /// One key.
    case key(SearchDocKey)
    /// A millisecond's first and last keys.
    case range(SearchDocKey, SearchDocKey)

    /// Binds the case's values.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        switch self {
        case .key(let key):
            try cursor.bind(key.rawValue)
        case .range(let first, let last):
            try cursor.bind(first.rawValue)
            try cursor.bind(last.rawValue)
        }
    }
}

/// The FTS5 index's writes (contentless with delete: a row is deleted by its rowid alone).
enum TextIndexWrite: StoreStatement {
    /// A record's tokens and field tokens at its key.
    case insert
    /// A record's row by key.
    case delete
    /// Every row (sign-out).
    case deleteAll

    /// The bindings.
    typealias Bindings = TextIndexBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .insert: "INSERT INTO search_text (rowid, t, f) VALUES (?, ?, ?)"
        case .delete: "DELETE FROM search_text WHERE rowid = ?"
        case .deleteAll: "INSERT INTO search_text (search_text) VALUES ('delete-all')"
        }
    }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
    /// Once per written message.
    var heat: StatementHeat { .hot }
}

/// The bindings of `TextIndexWrite`.
enum TextIndexBindings: SQLBindable {
    /// A row's key and its two columns as the tokenizer reads them.
    case row(SearchDocKey, text: String, fields: String)
    /// A key.
    case key(SearchDocKey)
    /// No parameters.
    case none

    /// Binds the case's values.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        switch self {
        case .row(let key, let text, let fields):
            try cursor.bind(key.rawValue)
            try cursor.bind(text)
            try cursor.bind(fields)
        case .key(let key):
            try cursor.bind(key.rawValue)
        case .none:
            break
        }
    }
}

/// `search_meta`: one value per `SearchMetaKey`, stored as the eight big-endian bytes of an integer or as text.
enum SearchMetaStatement: StoreStatement {
    /// Sets a key.
    case set
    /// Removes every key (sign-out).
    case clear

    /// The key and value, or none.
    typealias Bindings = SearchMetaBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .set: "INSERT INTO search_meta (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value"
        case .clear: "DELETE FROM search_meta"
        }
    }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
}

/// The bindings of `SearchMetaStatement`.
enum SearchMetaBindings: SQLBindable {
    /// One key and its bytes.
    case value(SearchMetaKey, [UInt8])
    /// One key and its integer (`appliedCommit`, `analyzer`).
    case integer(SearchMetaKey, Int64)
    /// No parameters.
    case none

    /// Binds the key and the value.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        switch self {
        case .value(let key, let value):
            try cursor.bind(key.rawValue)
            try cursor.bind(value)
        case .integer(let key, let value):
            try cursor.bind(key.rawValue)
            try cursor.bind(value)
        case .none:
            break
        }
    }
}

/// Reads one `search_meta` integer (the column is `ANY`: integers for counters and commits, bytes otherwise).
enum SearchMetaIntegerQuery: StoreQuery {
    /// By key.
    case value

    /// The key's raw value.
    typealias Bindings = String
    /// The integer.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT value FROM search_meta WHERE key = ?" }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
}

/// Reads one `search_meta` value of bytes.
enum SearchMetaQuery: StoreQuery {
    /// By key.
    case value

    /// The key's raw value.
    typealias Bindings = String
    /// The value's bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT value FROM search_meta WHERE key = ?" }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
}

/// The use tables (R7, R8, R12).
enum UseWrite: StoreStatement {
    /// A conversation's openings.
    case conversationOpenings
    /// A conversation's last send.
    case conversationSent
    /// A person's openings.
    case personOpenings
    /// A person's last reply.
    case personReplied
    /// Every conversation row (sign-out).
    case clearConversations
    /// Every person row (sign-out).
    case clearPeople
    /// Every recent search (sign-out).
    case clearRecentSearches

    /// The bindings.
    typealias Bindings = UseBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .conversationOpenings:
            """
            INSERT INTO use_conversation (room_id, last_sent_ms, openings, opened_days, last_opened) VALUES (?1, NULL, ?2, ?3, ?4)
            ON CONFLICT (room_id) DO UPDATE SET openings = excluded.openings, opened_days = excluded.opened_days,
              last_opened = excluded.last_opened
            """
        case .conversationSent:
            """
            INSERT INTO use_conversation (room_id, last_sent_ms, openings, opened_days) VALUES (?1, ?2, x'', x'')
            ON CONFLICT (room_id) DO UPDATE SET last_sent_ms = max(coalesce(last_sent_ms, ?2), ?2)
            """
        case .personOpenings:
            """
            INSERT INTO use_person (user_id, direct, last_replied_ms, openings, last_opened) VALUES (?1, 0, NULL, ?2, ?3)
            ON CONFLICT (user_id) DO UPDATE SET openings = excluded.openings, last_opened = excluded.last_opened
            """
        case .personReplied:
            """
            INSERT INTO use_person (user_id, direct, last_replied_ms, openings) VALUES (?1, 0, ?2, x'')
            ON CONFLICT (user_id) DO UPDATE SET last_replied_ms = max(coalesce(last_replied_ms, ?2), ?2)
            """
        case .clearConversations: "DELETE FROM use_conversation"
        case .clearPeople: "DELETE FROM use_person"
        case .clearRecentSearches: "DELETE FROM recent_search"
        }
    }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
}

/// The bindings of `UseWrite`.
enum UseBindings: SQLBindable {
    /// A conversation and a blob or a time.
    case conversation(RoomId, UseValue)
    /// A person and a blob or a time.
    case person(UserId, UseValue)
    /// No parameters.
    case none

    /// Binds the identifier, then the value.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        switch self {
        case .conversation(let room, let value):
            try room.bind(to: &cursor)
            try value.bind(to: &cursor)
        case .person(let user, let value):
            try user.bind(to: &cursor)
            try value.bind(to: &cursor)
        case .none:
            break
        }
    }
}

/// The value of a use write.
enum UseValue: SQLBindable {
    /// A person's `OpeningTimes` bytes and newest opening.
    case openings([UInt8], newest: Int64?)
    /// A conversation's `OpeningTimes` and `OpeningDays` bytes and newest opening.
    case conversationOpenings([UInt8], days: [UInt8], newest: Int64?)
    /// A time in ms.
    case time(Int64)

    /// Binds the bytes or the time.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        switch self {
        case .openings(let bytes, let newest):
            try cursor.bind(bytes)
            try newest.bind(to: &cursor)
        case .conversationOpenings(let bytes, let days, let newest):
            try cursor.bind(bytes)
            try cursor.bind(days)
            try newest.bind(to: &cursor)
        case .time(let ms): try cursor.bind(ms)
        }
    }
}

/// A conversation's openings and days opened.
struct ConversationOpeningsRow: SQLRowDecodable, Sendable {
    /// `openings`.
    let openings: [UInt8]
    /// `opened_days`.
    let days: [UInt8]

    /// Decodes `openings, opened_days`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        openings = try row.blob(0)
        days = try row.blob(1)
    }
}

/// Reads a conversation's openings and days opened.
enum ConversationOpeningsQuery: StoreQuery {
    /// By room.
    case byRoom

    /// The room ID's text.
    typealias Bindings = String
    /// The row.
    typealias Row = ConversationOpeningsRow

    /// The SQL.
    var sql: StaticString { "SELECT openings, opened_days FROM use_conversation WHERE room_id = ?" }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
    /// Once per opening.
    var heat: StatementHeat { .hot }
}

/// Reads one item's openings.
enum OpeningsQuery: StoreQuery {
    /// A conversation's.
    case conversation
    /// A person's.
    case person

    /// The identifier's text.
    typealias Bindings = String
    /// `OpeningTimes`' bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .conversation: "SELECT openings FROM use_conversation WHERE room_id = ?"
        case .person: "SELECT openings FROM use_person WHERE user_id = ?"
        }
    }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
    /// Once per opening.
    var heat: StatementHeat { .hot }
}

/// The move's progress per conversation (`move_conversation` version 2, search move section 2), written only by the
/// move.
enum MoveConversationWrite: StoreStatement {
    /// A conversation of the starting set, nothing walked: where its walk starts and its walk events to move.
    case start
    /// A batch of its walk: the new position, the walk events it handed over (`moved`, in the unit of `to_move`, so
    /// `moved` reaches `to_move` as the walk ends), and, for its last batch, the file's move batch number (raised in
    /// the same transaction just before), so the store mirrors it once that batch is checkpointed.
    case batch

    /// The bindings.
    typealias Bindings = MoveRowBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .start:
            """
            INSERT INTO move_conversation (room_id, below_event, to_move, moved, done) VALUES (?, ?, ?, 0, 0)
            ON CONFLICT (room_id) DO NOTHING
            """
        case .batch:
            """
            UPDATE move_conversation SET below_event = ?1, moved = moved + ?2,
              done = CASE WHEN ?3 = 1 THEN (SELECT value FROM search_meta WHERE key = 'moveBatch') ELSE done END
            WHERE room_id = ?4
            """
        }
    }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
}

/// The bindings of `MoveConversationWrite`.
enum MoveRowBindings: SQLBindable {
    /// A start: the room, where its walk starts, and its walk events to move.
    case start(RoomId, below: Int64?, toMove: Int64)
    /// A batch: the position, the walk events handed over, whether it is the last, the room.
    case batch(RoomId, below: Int64?, walked: Int64, last: Bool)

    /// Binds the case's values in statement order.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        switch self {
        case .start(let room, let below, let toMove):
            try room.bind(to: &cursor)
            try below.bind(to: &cursor)
            try cursor.bind(toMove)
        case .batch(let room, let below, let walked, let last):
            try below.bind(to: &cursor)
            try cursor.bind(walked)
            try cursor.bind(last ? Int64(1) : Int64(0))
            try room.bind(to: &cursor)
        }
    }
}

/// One `move_conversation` row as read.
struct MoveRow: SQLRowDecodable, Sendable {
    /// The conversation.
    let room: RoomId
    /// The position.
    let below: Int64?
    /// Its walk events, counted by the move at the start.
    let toMove: Int64
    /// Its walk events handed over so far.
    let moved: Int64
    /// 0 until its walk ended; then the move batch that ended it.
    let done: Int64

    /// Decodes `room_id, below_event, to_move, moved, done`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            room = try RoomId(try row.text(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
        below = try row.optionalInt64(1)
        toMove = try row.int64(2)
        moved = try row.int64(3)
        done = try row.int64(4)
    }
}

/// Every `move_conversation` row.
enum MoveRowsQuery: StoreQuery {
    /// All of them.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// A row.
    typealias Row = MoveRow

    /// The SQL.
    var sql: StaticString { "SELECT room_id, below_event, to_move, moved, done FROM move_conversation" }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
}

/// Raises the file's move batch number by one (`search_meta.moveBatch`), the mark a checkpoint makes durable for the
/// store's mirror of "moved".
enum MoveBatchCount: StoreStatement {
    /// The raise.
    case raise

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO search_meta (key, value) VALUES ('moveBatch', 1)
        ON CONFLICT (key) DO UPDATE SET value = value + 1
        """
    }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
}
