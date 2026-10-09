/// Looks up the integer of an identifier text (hot: once per identifier per event applied).
enum InternLookupQuery: StoreQuery, CaseIterable {
    /// `room_ref` by `room_id`.
    case room
    /// `user_ref` by `user_id`.
    case user

    /// The identifier text.
    typealias Bindings = String
    /// The rowid.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .room: "SELECT room_nid FROM room_ref WHERE room_id = ?"
        case .user: "SELECT user_nid FROM user_ref WHERE user_id = ?"
        }
    }

    /// `datacore`.
    var module: SchemaModuleID { .dataCore }
    /// Runs per event.
    var heat: StatementHeat { .hot }
    /// The column read, for failure locations.
    var column: String {
        switch self {
        case .room: "room_nid"
        case .user: "user_nid"
        }
    }
}

/// Inserts a room or user ID; the caller reads the new rowid from the connection.
///
/// No `RETURNING`: SQLite runs a `RETURNING` insert as a multi-row write with a statement journal, and inside a room
/// savepoint every such statement copies the pages it touches into the in-memory sub-journal and, at its end, walks
/// that journal from its start to truncate it, so a room's cost grew with the square of its size (a large join
/// interns one user per member). A single-row insert without it needs no statement journal.
enum InternInsertStatement: StoreStatement, CaseIterable {
    /// Into `room_ref`.
    case room
    /// Into `user_ref`.
    case user

    /// The identifier text.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .room: "INSERT INTO room_ref (room_id) VALUES (?)"
        case .user: "INSERT INTO user_ref (user_id) VALUES (?)"
        }
    }

    /// `datacore`.
    var module: SchemaModuleID { .dataCore }
    /// Runs per event.
    var heat: StatementHeat { .hot }
}

/// Looks up an event's integer and container room.
enum InternEventLookupQuery: StoreQuery, CaseIterable {
    /// `event_ref` by `event_id`.
    case event

    /// The event ID text.
    typealias Bindings = String
    /// The integer and container.
    typealias Row = EventReference

    /// The SQL.
    var sql: StaticString { "SELECT event_nid, room_nid FROM event_ref WHERE event_id = ?" }
    /// `datacore`.
    var module: SchemaModuleID { .dataCore }
    /// Runs per event.
    var heat: StatementHeat { .hot }
}

/// Inserts an event ID with its container room; the caller reads the new rowid from the connection, for the reason
/// `InternInsertStatement` gives.
enum InternEventInsertStatement: StoreStatement, CaseIterable {
    /// Into `event_ref`.
    case event

    /// The event ID text and the container room.
    typealias Bindings = Parameters<String, RoomNid>

    /// The SQL.
    var sql: StaticString { "INSERT INTO event_ref (event_id, room_nid) VALUES (?, ?)" }
    /// `datacore`.
    var module: SchemaModuleID { .dataCore }
    /// Runs per event.
    var heat: StatementHeat { .hot }
}

/// Deletes an evicted event's `event_ref` row unless it holds the greatest integer (DC 16, attack R2-PERFORMANCE-07).
///
/// `event_nid` is an `INTEGER PRIMARY KEY` without `AUTOINCREMENT`, so SQLite gives a new row the greatest rowid
/// plus one: deleting the greatest row would let the next event take an integer a notification identifier or a pruned
/// row may still name. Keeping that one row makes every integer ever handed out unique for the store's life.
enum InternEventReleaseStatement: StoreStatement, CaseIterable {
    /// From `event_ref`.
    case event

    /// The integer.
    typealias Bindings = InternedRowID

    /// The SQL.
    var sql: StaticString {
        "DELETE FROM event_ref WHERE event_nid = ?1 AND event_nid < (SELECT max(event_nid) FROM event_ref)"
    }
    /// `datacore`.
    var module: SchemaModuleID { .dataCore }
}

/// Reads the identifier text behind an integer (repositories rendering rows).
enum InternReverseQuery: StoreQuery, CaseIterable {
    /// `room_ref.room_id`.
    case room
    /// `user_ref.user_id`.
    case user
    /// `event_ref.event_id`.
    case event

    /// Bound as the rowid of any kind.
    typealias Bindings = InternedRowID
    /// The text.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .room: "SELECT room_id FROM room_ref WHERE room_nid = ?"
        case .user: "SELECT user_id FROM user_ref WHERE user_nid = ?"
        case .event: "SELECT event_id FROM event_ref WHERE event_nid = ?"
        }
    }

    /// `datacore`.
    var module: SchemaModuleID { .dataCore }
    /// Runs per rendered row.
    var heat: StatementHeat { .hot }
    /// The column read, for failure locations.
    var column: String {
        switch self {
        case .room: "room_id"
        case .user: "user_id"
        case .event: "event_id"
        }
    }
}

/// The rowid of an interned ID of any kind, so one reverse query binds rooms, users and events alike.
struct InternedRowID: SQLBindable {
    /// The rowid.
    let value: Int64

    /// Binds the rowid.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try cursor.bind(value)
    }
}

extension EventReference: SQLRowDecodable {
    /// Decodes `event_nid, room_nid`; a non-positive value is `corruptRow(.outOfRange)`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        let rawEvent = try row.int64(0)
        let rawRoom = try row.int64(1)
        do {
            nid = try EventNid(rawEvent)
            container = try RoomNid(rawRoom)
        } catch {
            throw row.failure(0, .outOfRange)
        }
    }
}
