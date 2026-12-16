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

/// Rooms and events in a synthetic timeline.
enum SyntheticTimelineSQL {
    /// Inserts one synthetic room.
    /// Room index, room ID, name and the newest message's timestamp, absent for a room without messages.
    static let insertRoom: some StoreStatement<Parameters<Int, String, String, Int64?>> = SyntheticTimelineModule.statement(
        "INSERT INTO synthetic_room (room_index, room_id, name, last_activity) VALUES (?, ?, ?, ?)"
    )

    /// Inserts one synthetic message.
    /// Room index, position, event ID, sender, timestamp and body.
    static let insertEvent: some StoreStatement<Parameters<Int, Int, String, String, Int64, String>> = SyntheticTimelineModule.statement(
        """
        INSERT INTO synthetic_event (room_index, position, event_id, sender, origin_ts, body)
        VALUES (?, ?, ?, ?, ?, ?)
        """
    )

    /// Reads every synthetic room in index order.
    /// Every room.
    static let allRooms: some StoreQuery<NoBindings, StoredSyntheticRoom> = SyntheticTimelineModule.query(
        "SELECT room_index, room_id, name, last_activity FROM synthetic_room ORDER BY room_index"
    )

    /// Reads every synthetic message in room and position order.
    /// Every message.
    static let allEvents: some StoreQuery<NoBindings, StoredSyntheticEvent> = SyntheticTimelineModule.query(
        "SELECT room_index, position, event_id, sender, origin_ts, body FROM synthetic_event ORDER BY room_index, position"
    )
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
