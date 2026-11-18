package import FabricCore
package import FabricStore

/// How many people a room holds by its server's own count (`m.joined_member_count` plus `m.invited_member_count`, kept
/// in `server_hint`), which a room whose member list is still partial knows before its members load: a reader that
/// decides by a room's size reads the larger of this and the members it knows, so a large room never passes for a
/// small one while its list loads.
package enum RoomPeopleCount {
    /// The joined and invited people `room` holds by its server's count, nil while the server sent neither count.
    package static func byServer(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int? {
        guard case .interned(let nid) = try snapshot.lookup(room), let counts = try snapshot.query(ServerPeopleCountQuery.ofRoom, nid).first,
            counts.joined != nil || counts.invited != nil
        else {
            return nil
        }
        return Int(clamping: (counts.joined ?? 0) + (counts.invited ?? 0))
    }
}

/// A room's server counts.
private enum ServerPeopleCountQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The counts.
    typealias Row = ServerPeopleCounts

    /// The SQL.
    var sql: StaticString { "SELECT joined_count, invited_count FROM server_hint WHERE room_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// `m.joined_member_count` and `m.invited_member_count`, when sent.
private struct ServerPeopleCounts: Sendable, SQLRowDecodable {
    /// Joined.
    let joined: Int64?
    /// Invited.
    let invited: Int64?

    /// Decodes `joined_count, invited_count`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        joined = try row.optionalInt64(0)
        invited = try row.optionalInt64(1)
    }
}
