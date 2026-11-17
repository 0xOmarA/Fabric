internal import FabricCore
internal import FabricStore

/// The next conversation holding events after a room number, by `event_room_type`: one seek per conversation, so
/// listing every conversation the store holds costs the number of conversations, not of events.
enum MoveNextConversationQuery: StoreQuery {
    /// After a room number.
    case after

    /// The room number listed last (0 before the first).
    typealias Bindings = Int64
    /// The next room number.
    typealias Row = RoomNid

    /// The SQL.
    var sql: StaticString { "SELECT room_nid FROM event WHERE room_nid > ? ORDER BY room_nid LIMIT 1" }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
}

/// One type's part of a batch of a conversation's walk: its events of that type below a position, newest first (by
/// the store's event number). It reads `event_room_type` in its own order (room, type, event number) from the
/// position down and stops at the limit, so a batch costs the same in a conversation of ten events and of a million;
/// one statement over every type (`type IN (...)`) would read the whole conversation to sort it.
enum MoveWalkQuery: StoreQuery {
    /// Below a position.
    case below

    /// The room, the type, the exclusive upper event number, the limit.
    typealias Bindings = Parameters<RoomNid, String, Int64, Int64>
    /// An event, its sender and its time.
    typealias Row = MoveWalkRow

    /// The SQL; one seek of `event_room_type`.
    var sql: StaticString {
        """
        SELECT event_nid, sender_nid, origin_ts FROM event
        WHERE room_nid = ?1 AND type = ?2 AND event_nid < ?3 AND state_key IS NULL AND timeline_entry = 2 AND redaction = 1
        ORDER BY event_nid DESC LIMIT ?4
        """
    }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
    /// Once per type per batch of the move.
    var heat: StatementHeat { .hot }

    /// The searchable types, as `SearchRebuild` lists a room's indexable events.
    static let types = ["m.room.message", "m.sticker", "m.poll.start", "org.matrix.msc3381.poll.start", "m.room.encrypted"]
}

/// How many searchable events of one type a conversation holds: the move's `to_move`, counted once, at the start.
enum MoveCountQuery: StoreQuery {
    /// One room and type.
    case of

    /// The room and the type.
    typealias Bindings = Parameters<RoomNid, String>
    /// The count.
    typealias Row = Int64

    /// The SQL; one range of `event_room_type`.
    var sql: StaticString {
        "SELECT count(*) FROM event WHERE room_nid = ?1 AND type = ?2 AND state_key IS NULL AND timeline_entry = 2 AND redaction = 1"
    }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
}

/// When the person last opened each conversation (`room_opened`, DC 16), the walk's first order after the open one.
enum MoveOpenedQuery: StoreQuery {
    /// Every opened conversation.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// A room and its newest opening.
    typealias Row = MoveRoomMoment

    /// The SQL.
    var sql: StaticString { "SELECT room_nid, opened_ms FROM room_opened" }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
}

/// When each conversation last moved (`room_summary.bump_ts`), the walk's order after the opened ones.
enum MoveActivityQuery: StoreQuery {
    /// Every summarised conversation.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// A room and its last activity.
    typealias Row = MoveRoomMoment

    /// The SQL.
    var sql: StaticString { "SELECT room_nid, bump_ts FROM room_summary" }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
}

/// One event of a walk.
struct MoveWalkRow: SQLRowDecodable, Sendable, Equatable {
    /// The event.
    let event: EventNid
    /// Its sender.
    let sender: UserNid
    /// Its time on the sender's server, in milliseconds.
    let sent: Int64

    /// Decodes `event_nid, sender_nid, origin_ts`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            event = try EventNid(try row.int64(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
        do {
            sender = try UserNid(try row.int64(1))
        } catch {
            throw row.failure(1, .outOfRange)
        }
        sent = try row.int64(2)
    }
}

/// A room and a moment of it, in milliseconds.
struct MoveRoomMoment: SQLRowDecodable, Sendable, Equatable {
    /// The room.
    let room: RoomNid
    /// The moment.
    let milliseconds: Int64

    /// Decodes `room_nid, <milliseconds>`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            room = try RoomNid(try row.int64(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
        milliseconds = try row.int64(1)
    }
}
