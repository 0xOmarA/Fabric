package import FabricStore

/// The tables a seeded synthetic timeline lives in, until the data core's own schema takes their place.
///
/// The data core's room and timeline tables arrive in a later wave, but benchmarks and store tests need a
/// store with thousands of rooms now. This module is the smallest schema that holds a `SyntheticTimeline`
/// faithfully, so its rows can be read back and compared with the plan; DC replaces it by conforming its own
/// writer to the same seeding flow once its schema exists. It is registered only in stores that tests and
/// benchmarks create, never in a production store.
package enum SyntheticTimelineModule: SchemaModule {
    /// `synthetic_timeline`.
    package static let id = SchemaModuleID("synthetic_timeline")
    /// Version 1.
    package static let currentVersion = SchemaVersion.first
    /// Every build reads it.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    package static let minWriterBuild = BuildFloor.anyBuild
    /// One row per room and one per message.
    package static let creation: [StaticString] = [
        """
        CREATE TABLE synthetic_room (
          room_index     INTEGER PRIMARY KEY,
          room_id        TEXT    NOT NULL UNIQUE,
          name           TEXT    NOT NULL,
          last_activity  INTEGER
        ) STRICT
        """,
        """
        CREATE TABLE synthetic_event (
          room_index  INTEGER NOT NULL,
          position    INTEGER NOT NULL,
          event_id    TEXT    NOT NULL,
          sender      TEXT    NOT NULL,
          origin_ts   INTEGER NOT NULL,
          body        TEXT    NOT NULL,
          PRIMARY KEY (room_index, position)
        ) STRICT, WITHOUT ROWID
        """,
    ]
    /// No steps.
    package static let steps: [MigrationStep] = []
}

/// Inserts one synthetic room.
enum SyntheticRoomInsert: StoreStatement {
    /// The insert.
    case room

    /// Room index, room ID, name and the newest message's timestamp, absent for a room without messages.
    typealias Bindings = Parameters<Int, String, String, Int64?>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO synthetic_room (room_index, room_id, name, last_activity) VALUES (?, ?, ?, ?)"
    }
    /// The synthetic timeline module.
    var module: SchemaModuleID { SyntheticTimelineModule.id }
}

/// Inserts one synthetic message.
enum SyntheticEventInsert: StoreStatement {
    /// The insert.
    case event

    /// Room index, position, event ID, sender, timestamp and body.
    typealias Bindings = Parameters<Int, Int, String, String, Int64, String>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO synthetic_event (room_index, position, event_id, sender, origin_ts, body)
        VALUES (?, ?, ?, ?, ?, ?)
        """
    }
    /// The synthetic timeline module.
    var module: SchemaModuleID { SyntheticTimelineModule.id }
}

/// Reads every synthetic room in index order.
enum SyntheticRoomRows: StoreQuery {
    /// Every room.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One room row.
    typealias Row = StoredSyntheticRoom

    /// The SQL.
    var sql: StaticString {
        "SELECT room_index, room_id, name, last_activity FROM synthetic_room ORDER BY room_index"
    }
    /// The synthetic timeline module.
    var module: SchemaModuleID { SyntheticTimelineModule.id }
}

/// Reads every synthetic message in room and position order.
enum SyntheticEventRows: StoreQuery {
    /// Every message.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One message row.
    typealias Row = StoredSyntheticEvent

    /// The SQL.
    var sql: StaticString {
        "SELECT room_index, position, event_id, sender, origin_ts, body FROM synthetic_event ORDER BY room_index, position"
    }
    /// The synthetic timeline module.
    var module: SchemaModuleID { SyntheticTimelineModule.id }
}

/// A `synthetic_room` row as stored.
struct StoredSyntheticRoom: SQLRowDecodable, Sendable {
    /// The room's place in the timeline.
    let index: Int
    /// The room ID text.
    let roomId: String
    /// The display name.
    let name: String
    /// The newest message's timestamp, absent for a room without messages.
    let lastActivityMilliseconds: Int64?

    /// Decodes `room_index, room_id, name, last_activity`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        index = Int(try row.int64(0))
        roomId = try row.text(1)
        name = try row.text(2)
        lastActivityMilliseconds = try row.optionalInt64(3)
    }
}

/// A `synthetic_event` row as stored.
struct StoredSyntheticEvent: SQLRowDecodable, Sendable {
    /// The room's place in the timeline.
    let roomIndex: Int
    /// The message's place in its room.
    let position: Int
    /// The event ID text.
    let eventId: String
    /// The sender's user ID text.
    let sender: String
    /// The `origin_server_ts`.
    let originServerTimestamp: Int64
    /// The plain-text body.
    let body: String

    /// Decodes `room_index, position, event_id, sender, origin_ts, body`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        roomIndex = Int(try row.int64(0))
        position = Int(try row.int64(1))
        eventId = try row.text(2)
        sender = try row.text(3)
        originServerTimestamp = try row.int64(4)
        body = try row.text(5)
    }
}
