internal import FabricStore

// The statements of the space graph (DC 3.5, 9.6). A room's space state keys are read through the
// `room_state` primary key prefix (room, type); edges by parent through the `space_edge` primary key. Reads
// by child and by closure member walk the small graph tables and are ordinary.

/// A room's state events of one space type with their content and timestamp (hot: per dirty space room).
/// Per dirty space room.
enum SpaceStateQuery {
    /// Binds the room and the type (`m.space.child` or `m.space.parent`).
    static let ofType: some HotQuery<Parameters<RoomNid, String>, SpaceStateRow> = SyncModule.hotQuery(
        """
        SELECT s.state_key, s.validity, e.raw, e.origin_ts, e.sender_nid FROM room_state AS s
        JOIN event AS e ON e.event_nid = s.event_nid WHERE s.room_nid = ? AND s.type = ?
        """
    )
}

/// One space state key of a room (hot).
/// Per edge recomputed.
enum SpaceStateKeyQuery {
    /// Binds the room, the type and the state key.
    static let byKey: some HotQuery<Parameters<RoomNid, String, String>, SpaceStateRow> = SyncModule.hotQuery(
        """
        SELECT s.state_key, s.validity, e.raw, e.origin_ts, e.sender_nid FROM room_state AS s
        JOIN event AS e ON e.event_nid = s.event_nid WHERE s.room_nid = ? AND s.type = ? AND s.state_key = ?
        """
    )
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
enum SpaceAncestorQuery {
    /// Binds the room.
    static let ofRoom: some StoreQuery<RoomNid, RoomNid> = SyncModule.query("SELECT space_nid FROM space_closure WHERE room_nid = ?")
}

/// The stored closure of one space.
enum SpaceClosureQuery {
    /// Binds the space.
    static let ofSpace: some StoreQuery<RoomNid, ClosureRow> = SyncModule.query(
        "SELECT room_nid, depth FROM space_closure WHERE space_nid = ?"
    )
}

/// A room's kind and own membership as the graph reads them (hot).
/// Per room the graph touches.
enum SpaceRoomQuery {
    /// Binds the room.
    static let ofRoom: some HotQuery<RoomNid, SpaceRoomRow> = SyncModule.hotQuery(
        "SELECT s.kind, m.own_membership FROM room_summary AS s JOIN room_meta AS m ON m.room_nid = s.room_nid WHERE s.room_nid = ?"
    )
}

/// Writes or replaces one edge.
enum SpaceEdgeUpsert {
    /// Parent, child, origin, order, timestamp.
    static let row: some StoreStatement<Parameters<RoomNid, RoomNid, EdgeOrigin, String?, Int64>> = SyncModule.statement(
        """
        INSERT INTO space_edge (parent_nid, child_nid, origin, order_str, edge_ts) VALUES (?, ?, ?, ?, ?)
        ON CONFLICT (parent_nid, child_nid) DO UPDATE SET
          origin = excluded.origin, order_str = excluded.order_str, edge_ts = excluded.edge_ts
        """
    )
}

/// Deletes one edge.
enum SpaceEdgeDelete {
    /// Parent and child.
    static let row: some StoreStatement<Parameters<RoomNid, RoomNid>> = SyncModule.statement(
        "DELETE FROM space_edge WHERE parent_nid = ? AND child_nid = ?"
    )
}

/// Writes or replaces one closure row.
enum SpaceClosureUpsert {
    /// Space, room, depth.
    static let row: some StoreStatement<Parameters<RoomNid, RoomNid, Int64>> = SyncModule.statement(
        """
        INSERT INTO space_closure (space_nid, room_nid, depth) VALUES (?, ?, ?)
        ON CONFLICT (space_nid, room_nid) DO UPDATE SET depth = excluded.depth
        """
    )
}

/// Deletes one closure row.
enum SpaceClosureDelete {
    /// Space and room.
    static let row: some StoreStatement<Parameters<RoomNid, RoomNid>> = SyncModule.statement(
        "DELETE FROM space_closure WHERE space_nid = ? AND room_nid = ?"
    )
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
