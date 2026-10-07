package import FabricAPI
package import FabricCore
internal import FabricE2EE
package import FabricStore

/// One page of the rooms the server says the user shares with another user (`mutual_rooms.yaml`).
package struct MutualRoomsPage: Sendable, Equatable {
    /// The shared rooms of this page.
    package let rooms: [RoomId]
    /// How many rooms the user shares with the other in all, as the server counts them.
    package let total: Int64
    /// The token of the next page; absent on the last page.
    package let next: String?

    /// A page from its parts.
    package init(rooms: [RoomId], total: Int64, next: String?) {
        self.rooms = rooms
        self.total = total
        self.next = next
    }
}

/// A room two users share, with what vouches for it.
package struct MutualRoom: Sendable, Hashable {
    /// The room.
    package let room: RoomId
    /// Who knows it.
    package let source: MutualRoomSource

    /// A shared room from its parts.
    package init(room: RoomId, source: MutualRoomSource) {
        self.room = room
        self.source = source
    }
}

/// Where the knowledge of a shared room comes from (DC 9.9: the server's list is merged with the local
/// `room_member` rows, so the profile shows something at once and the server's list completes it).
package enum MutualRoomSource: Sendable, Hashable {
    /// Both the account store and the server list it.
    case both
    /// Only the account store shows both users joined (the server's list may be later, or paged away).
    case local
    /// Only the server lists it (a room the account store has not loaded the members of).
    case server
}

/// The shared rooms of the user and another user, from the two sources.
///
/// ```swift
/// let local = try MutualRooms.local(with: bob, as: me, in: snapshot)
/// let page = try await reader.mutualRooms(with: bob, from: nil)
/// let shown = MutualRooms.merged(local: local, server: page.rooms)
/// ```
package enum MutualRooms {
    /// The rooms in which the account store shows both `me` and `other` joined. Only rooms whose member rows
    /// the store holds can appear, which is why the server's list completes it.
    package static func local(with other: UserId, as me: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RoomId] {
        guard case .interned(let mine) = try snapshot.lookup(me), case .interned(let theirs) = try snapshot.lookup(other) else {
            return []
        }
        var rooms: [RoomId] = []
        for row in try snapshot.query(SharedJoinedRoomsQuery.between, Parameters(mine, theirs)) {
            if case .interned(let room) = try snapshot.identifier(of: row.room) {
                rooms.append(room)
            }
        }
        return rooms
    }

    /// The union of the two lists: rooms both know first, then the local-only ones, then the server-only ones,
    /// each group in the order its source gave.
    package static func merged(local: [RoomId], server: [RoomId]) -> [MutualRoom] {
        let serverSet = Set(server)
        let localSet = Set(local)
        var seen: Set<RoomId> = []
        var both: [MutualRoom] = []
        var localOnly: [MutualRoom] = []
        var serverOnly: [MutualRoom] = []
        for room in local where seen.insert(room).inserted {
            if serverSet.contains(room) {
                both.append(MutualRoom(room: room, source: .both))
            } else {
                localOnly.append(MutualRoom(room: room, source: .local))
            }
        }
        for room in server where !localSet.contains(room) && seen.insert(room).inserted {
            serverOnly.append(MutualRoom(room: room, source: .server))
        }
        return both + localOnly + serverOnly
    }
}

/// The server's list, as one page.
extension DirectoryReader {
    /// A page of the rooms the user shares with `other`, after the page that ended at `from`.
    package func mutualRooms(with other: UserId, from: String? = nil, trace: TraceID = .random()) async throws(NetworkFailure) -> MutualRoomsPage {
        let response = try await sender.read(
            GetMutualRooms(userId: other, from: from), scope: device.scope, options: Self.options(trace: trace, remote: nil, caching: .off)
        ).value
        return MutualRoomsPage(rooms: response.joined, total: response.count, next: response.nextBatch)
    }
}

/// The rooms two users are both joined to, by integers.
enum SharedJoinedRoomsQuery: StoreQuery {
    /// Between two users.
    case between

    /// The account's user and the other user.
    typealias Bindings = Parameters<UserNid, UserNid>
    /// A shared room.
    typealias Row = SharedRoomRow

    /// The SQL: the other user's joined rooms through `room_member_by_user`, each checked against the account's
    /// row by primary key.
    var sql: StaticString {
        """
        SELECT theirs.room_nid FROM room_member AS theirs
        JOIN room_member AS mine ON mine.room_nid = theirs.room_nid AND mine.user_nid = ?1 AND mine.membership = 1
        WHERE theirs.user_nid = ?2 AND theirs.membership = 1
        ORDER BY theirs.room_nid
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One shared room's integer.
struct SharedRoomRow: Sendable, Equatable, SQLRowDecodable {
    /// The room.
    let room: RoomNid

    /// Decodes column 0.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try RoomNid(row: row)
    }
}
