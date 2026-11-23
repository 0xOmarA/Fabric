package import FabricCore
package import FabricStore

/// The conversations message search covers (search spec C1, agent access 15.17): every room the account is joined to
/// or has left, and every public room it never joined that is stored because anyone may read it (owner 2026-11-22), as
/// the store's own membership says; invitations, knocks and bans hold no messages search reads. Who
/// may see each is the caller's to decide (a program's grant, `RoomVisibilityReading`); this only lists them.
///
/// ```swift
/// let rooms = try SearchedRooms.of(in: snapshot)   // joined, left and readable not joined, in room order
/// ```
package enum SearchedRooms {
    /// The joined, left and readable never-joined rooms of the account whose store `snapshot` reads.
    package static func of(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RoomId] {
        var rooms: [RoomId] = []
        for nid in try snapshot.query(JoinedOrLeftRoomsQuery.all, NoBindings()) {
            if case .interned(let room) = try snapshot.identifier(of: nid) {
                rooms.append(room)
            }
        }
        return rooms
    }
}

/// The rooms the account is joined to, has left, or reads without joining, by integer.
enum JoinedOrLeftRoomsQuery: StoreQuery {
    /// Every one.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// A room.
    typealias Row = RoomNid

    /// The SQL: `room_meta` holds one row per room the store knows, a small table read once per search call.
    var sql: StaticString { "SELECT room_nid FROM room_meta WHERE own_membership IN (1, 4, 6) ORDER BY room_nid" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

extension SearchedRooms {
    /// The rooms in which the store holds `person`, in any membership, left and banned ones included: where a message
    /// of theirs may be. Empty for a person the store never interned.
    package static func memberRooms(of person: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RoomId] {
        guard case .interned(let nid) = try snapshot.lookup(person) else {
            return []
        }
        var rooms: [RoomId] = []
        for room in try snapshot.query(RoomsOfMemberQuery.ofUser, nid) {
            if case .interned(let id) = try snapshot.identifier(of: room) {
                rooms.append(id)
            }
        }
        return rooms
    }
}

/// The rooms holding a member row of a user, in any membership.
enum RoomsOfMemberQuery: StoreQuery {
    /// By user.
    case ofUser

    /// The user.
    typealias Bindings = UserNid
    /// A room.
    typealias Row = RoomNid

    /// The SQL, over `room_member_by_user`.
    var sql: StaticString { "SELECT room_nid FROM room_member WHERE user_nid = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
