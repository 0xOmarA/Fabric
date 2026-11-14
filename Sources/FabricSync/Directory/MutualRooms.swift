package import FabricAPI
package import FabricCore
package import FabricJSON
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
/// guard case .page(let page) = try await reader.mutualRooms(with: bob, from: nil) else { showStoreListAlone() }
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

    /// Whether the store's list may miss shared rooms: some room the account is joined to has a partial member list
    /// (DC 9.3), so the other user's membership there is not known. The profile then says it shows the conversations
    /// on this Mac until every member list is complete.
    package static func localCoverage(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> MutualLocalCoverage {
        try snapshot.query(PartialJoinedRoomProbe.any, NoBindings()).isEmpty ? .complete : .partial
    }

    /// `shown` extended by the store's rooms `local` and a server page `server`, every row shown keeping its place
    /// (CR-W14-21): a shown room either list names again is marked as known to the other source where it stands, the
    /// store's new rooms follow, then the server's new rooms, each in the order its source gave.
    package static func extended(_ shown: [MutualRoom], local: [RoomId], server: [RoomId]) -> [MutualRoom] {
        let localSet = Set(local)
        let serverSet = Set(server)
        var rows = shown.map { row in
            switch row.source {
            case .local where serverSet.contains(row.room), .server where localSet.contains(row.room): MutualRoom(room: row.room, source: .both)
            case .both, .local, .server: row
            }
        }
        var seen = Set(rows.map(\.room))
        for room in local where seen.insert(room).inserted {
            rows.append(MutualRoom(room: room, source: serverSet.contains(room) ? .both : .local))
        }
        for room in server where seen.insert(room).inserted {
            rows.append(MutualRoom(room: room, source: .server))
        }
        return rows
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

/// Whether the store's shared rooms are complete.
package enum MutualLocalCoverage: Sendable, Hashable {
    /// Every room the account is joined to has its whole member list.
    case complete
    /// Some joined room's member list is partial, so a shared room may be missing.
    case partial
}

/// What the server answered for the shared rooms.
package enum MutualRoomsRead: Sendable, Equatable {
    /// A page of the server's list.
    case page(MutualRoomsPage)
    /// The server does not say it serves the list (`MutualRoomsRoute`), so nothing was sent.
    case notServed
}

/// Whether a server says it serves `GET /_matrix/client/v1/mutual_rooms` (`GetMutualRooms`), by version or by flag
/// (FEATURES FOLLOW THE SERVER, owner decision 15): it advertises v1.19, where the endpoint was added, or lists
/// `uk.half-shot.msc2666.query_mutual_rooms.stable` as true in `unstable_features`, MSC2666's flag for "the stable path is
/// served" (Synapse lists it without advertising v1.19). MSC2666's other flag, `uk.half-shot.msc2666.query_mutual_rooms`,
/// names an unstable path Fabric does not send, so it alone reads as not served.
package enum MutualRoomsRoute: Sendable, Hashable {
    /// The stable endpoint is served.
    case served
    /// Nothing says it is: no request is sent.
    case notServed

    /// The first specification version whose servers serve `GET /mutual_rooms` (`mutual_rooms.md`, added in v1.19).
    package static let stableVersion = MatrixVersion(major: 1, minor: 19)
    /// MSC2666's `unstable_features` flag for the stable path.
    package static let stableFlag: JSONKey = "uk.half-shot.msc2666.query_mutual_rooms.stable"

    /// The route of a server advertising `versions`.
    package init(_ versions: SupportedVersions) {
        self = versions.advertises(atLeast: Self.stableVersion) || versions.unstableFeatures?.entries[Self.stableFlag] == true ? .served : .notServed
    }
}

/// The server's list, as one page.
extension DirectoryReader {
    /// A page of the rooms the user shares with `other`, after the page that ended at `from`, from a server that says it
    /// serves the list (`MutualRoomsRoute`); any other server is sent nothing and reads as not serving the list. A refusal
    /// (`M_UNRECOGNIZED` or a 404 from a server that said it serves it, an expired `from`) is thrown, so the profile says the
    /// server did not list them.
    package func mutualRooms(with other: UserId, from: String? = nil, trace: TraceID = .random()) async throws(NetworkFailure) -> MutualRoomsRead {
        guard case .served = MutualRoomsRoute(try await supportedVersions(trace: trace)) else {
            return .notServed
        }
        let response = try await sender.read(
            GetMutualRooms(userId: other, from: from), scope: device.scope, options: Self.options(trace: trace, remote: nil, caching: .off)
        ).value
        return .page(MutualRoomsPage(rooms: response.joined, total: response.count, next: response.nextBatch))
    }
}

/// Whether any joined room's member list is partial.
private enum PartialJoinedRoomProbe: StoreQuery {
    /// Any one.
    case any

    /// No parameters.
    typealias Bindings = NoBindings
    /// A room integer.
    typealias Row = Int64

    /// The SQL: `room_meta` holds one row per room the store knows, a small table.
    var sql: StaticString { "SELECT room_nid FROM room_meta WHERE own_membership = 1 AND member_coverage = 1 LIMIT 1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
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
