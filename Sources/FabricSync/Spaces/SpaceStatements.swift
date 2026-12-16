internal import FabricCore
internal import FabricStore

// The statements of the space graph (DC 3.5, 9.6). A room's space state keys are read through the
// `room_state` primary key prefix (room, type); edges by parent through the `space_edge` primary key. Reads
// by child and by closure member walk the small graph tables and are ordinary.

/// A room's state events of one space type with their content and timestamp (hot: per dirty space room).
/// Per dirty space room.
enum SpaceStateQuery: StoreQuery, SyncStatement, HotStatement {
    /// By room and type.
    case ofType

    /// The room and the type (`m.space.child` or `m.space.parent`).
    typealias Bindings = Parameters<RoomNid, String>
    /// One state key.
    typealias Row = SpaceStateRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT s.state_key, s.validity, e.raw, e.origin_ts, e.sender_nid FROM room_state AS s
        JOIN event AS e ON e.event_nid = s.event_nid WHERE s.room_nid = ? AND s.type = ?
        """
    }
}

/// One space state key of a room (hot).
/// Per edge recomputed.
enum SpaceStateKeyQuery: StoreQuery, SyncStatement, HotStatement {
    /// By room, type and state key.
    case byKey

    /// The room, the type and the state key.
    typealias Bindings = Parameters<RoomNid, String, String>
    /// The state key.
    typealias Row = SpaceStateRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT s.state_key, s.validity, e.raw, e.origin_ts, e.sender_nid FROM room_state AS s
        JOIN event AS e ON e.event_nid = s.event_nid WHERE s.room_nid = ? AND s.type = ? AND s.state_key = ?
        """
    }
}

/// Stored edges of the graph.
enum SpaceEdgeQuery: StoreQuery, SyncStatement {
    /// The edges of one parent.
    case ofParent
    /// The edges of one child.
    case ofChild

    /// The room.
    typealias Bindings = RoomNid
    /// One edge.
    typealias Row = SpaceEdgeValue

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .ofParent: "SELECT parent_nid, child_nid, origin, order_str, edge_ts FROM space_edge WHERE parent_nid = ?"
        case .ofChild: "SELECT parent_nid, child_nid, origin, order_str, edge_ts FROM space_edge WHERE child_nid = ?"
        }
    }
}

/// The joined spaces whose closure holds a room.
enum SpaceAncestorQuery: StoreQuery, SyncStatement {
    /// By member room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// One space.
    typealias Row = RoomNid

    /// The SQL.
    var sql: StaticString { "SELECT space_nid FROM space_closure WHERE room_nid = ?" }
}

/// The stored closure of one space.
enum SpaceClosureQuery: StoreQuery, SyncStatement {
    /// By space.
    case ofSpace

    /// The space.
    typealias Bindings = RoomNid
    /// One member.
    typealias Row = ClosureRow

    /// The SQL.
    var sql: StaticString { "SELECT room_nid, depth FROM space_closure WHERE space_nid = ?" }
}

/// A room's kind and own membership as the graph reads them (hot).
/// Per room the graph touches.
enum SpaceRoomQuery: StoreQuery, SyncStatement, HotStatement {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The kind and membership.
    typealias Row = SpaceRoomRow

    /// The SQL.
    var sql: StaticString {
        "SELECT s.kind, m.own_membership FROM room_summary AS s JOIN room_meta AS m ON m.room_nid = s.room_nid WHERE s.room_nid = ?"
    }
}

/// Writes or replaces one edge.
enum SpaceEdgeUpsert: SyncStatement {
    /// The upsert.
    case row

    /// Parent, child, origin, order, timestamp.
    typealias Bindings = Parameters<RoomNid, RoomNid, EdgeOrigin, String?, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO space_edge (parent_nid, child_nid, origin, order_str, edge_ts) VALUES (?, ?, ?, ?, ?)
        ON CONFLICT (parent_nid, child_nid) DO UPDATE SET
          origin = excluded.origin, order_str = excluded.order_str, edge_ts = excluded.edge_ts
        """
    }
}

/// Deletes one edge.
enum SpaceEdgeDelete: SyncStatement {
    /// The delete.
    case row

    /// Parent and child.
    typealias Bindings = Parameters<RoomNid, RoomNid>

    /// The SQL.
    var sql: StaticString { "DELETE FROM space_edge WHERE parent_nid = ? AND child_nid = ?" }
}

/// Writes or replaces one closure row.
enum SpaceClosureUpsert: SyncStatement {
    /// The upsert.
    case row

    /// Space, room, depth.
    typealias Bindings = Parameters<RoomNid, RoomNid, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO space_closure (space_nid, room_nid, depth) VALUES (?, ?, ?)
        ON CONFLICT (space_nid, room_nid) DO UPDATE SET depth = excluded.depth
        """
    }
}

/// Deletes one closure row.
enum SpaceClosureDelete: SyncStatement {
    /// The delete.
    case row

    /// Space and room.
    typealias Bindings = Parameters<RoomNid, RoomNid>

    /// The SQL.
    var sql: StaticString { "DELETE FROM space_closure WHERE space_nid = ? AND room_nid = ?" }
}

/// One space state key with its event.
struct SpaceStateRow: Sendable, SQLRowDecodable {
    /// The state key.
    let stateKey: String
    /// Whether the content is usable.
    let validity: StateContentValidity
    /// The event's stored bytes.
    let raw: [UInt8]
    /// The event's `origin_server_ts`.
    let timestamp: Int64
    /// The event's sender.
    let sender: UserNid

    /// Decodes `state_key, validity, raw, origin_ts, sender_nid`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        stateKey = try row.text(0)
        validity = try row.code(StateContentValidity.self, 1)
        raw = try row.blob(2)
        timestamp = try row.int64(3)
        sender = try RelationColumns.user(row, 4)
    }
}

/// One closure row.
struct ClosureRow: Sendable, SQLRowDecodable {
    /// The member room.
    let room: RoomNid
    /// Its depth below the space.
    let depth: Int64

    /// Decodes `room_nid, depth`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try RelationColumns.room(row, 0)
        depth = try row.int64(1)
    }
}

/// A room's kind and membership.
struct SpaceRoomRow: Sendable, SQLRowDecodable {
    /// The kind.
    let kind: RoomKind
    /// The user's membership.
    let membership: OwnMembership

    /// Decodes `kind, own_membership`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        kind = try row.code(RoomKind.self, 0)
        membership = try row.code(OwnMembership.self, 1)
    }

    /// Whether the room is a space the user has joined, whose children Fabric shows (DC 9.6).
    var isJoinedSpace: Bool {
        kind == .space && membership == .joined
    }
}
