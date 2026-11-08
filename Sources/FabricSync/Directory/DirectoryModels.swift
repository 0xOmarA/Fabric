package import FabricAPI
package import FabricCore
package import FabricProtocol
internal import FabricJSON

/// What the user asks a server's public room directory (`list_public_rooms.yaml`).
///
/// ```swift
/// let query = PublicRoomsQuery(search: "swift", server: nil, limit: 30, since: nil)
/// ```
package struct PublicRoomsQuery: Sendable, Hashable {
    /// The words a room must match; absent lists every room.
    package let search: String?
    /// The server whose directory is read; absent is the user's own homeserver.
    package let server: ServerName?
    /// The most rooms in one page.
    package let limit: Int64
    /// The token of the page after the one that ended there; absent asks for the first page.
    package let since: String?
    /// Which networks' rooms are listed: Matrix rooms only, every bridged network too, or one bridged network's
    /// (`list_public_rooms.yaml` `include_all_networks`, `third_party_instance_id`).
    package let network: DirectoryNetwork

    /// A query from its parts.
    package init(search: String?, server: ServerName?, limit: Int64, since: String?, network: DirectoryNetwork = .matrixOnly) {
        self.search = search
        self.server = server
        self.limit = limit
        self.since = since
        self.network = network
    }

    /// The query of the page after `page`, which this query answered: the same search, server and network with the
    /// page's `next_batch`, since a token is only valid for the listing it came from; nil on the last page.
    package func next(after page: PublicRoomsPage) -> PublicRoomsQuery? {
        page.next.map { PublicRoomsQuery(search: search, server: server, limit: limit, since: $0, network: network) }
    }
}

/// Which networks a public room listing covers (`third_party_networks.md`; `protocol.yaml`'s `instance_id` "is the
/// identifier to use as the `third_party_instance_id` in a request to POST /_matrix/client/v3/publicRooms").
package enum DirectoryNetwork: Sendable, Hashable {
    /// The server's own Matrix rooms (the server's default).
    case matrixOnly
    /// Every network the server's application services bridge, Matrix included (`include_all_networks: true`).
    case allNetworks
    /// One bridged network instance, by its `instance_id`.
    case instance(String)
}

/// One page of a public room directory.
package struct PublicRoomsPage: Sendable, Equatable {
    /// The rooms of the page, in the server's order.
    package let rooms: [PublicRoom]
    /// The token of the next page; absent on the last page.
    package let next: String?
    /// The token of the previous page; absent on the first page.
    package let previous: String?
    /// The server's estimate of how many rooms the whole directory holds, when it gave one.
    package let estimatedTotal: Int64?

    /// A page from its parts.
    package init(rooms: [PublicRoom], next: String?, previous: String?, estimatedTotal: Int64?) {
        self.rooms = rooms
        self.next = next
        self.previous = previous
        self.estimatedTotal = estimatedTotal
    }
}

/// One room of a public directory.
package struct PublicRoom: Sendable, Equatable {
    /// The room.
    package let id: RoomId
    /// Its name, when it has one.
    package let name: UserText?
    /// Its plain-text topic, when it has one.
    package let topic: UserText?
    /// Its canonical address, when it has one.
    package let alias: RoomAlias?
    /// How many members are joined.
    package let joinedMembers: Int64
    /// Whether anyone can read it without joining.
    package let worldReadable: Bool
    /// Whether guests may join it.
    package let guestsCanJoin: Bool
    /// Its avatar, when it has one the client can address.
    package let avatar: MxcUri?
    /// Its join rule; an absent rule means a public room, so it is absent here too and not guessed.
    package let joinRule: JoinRule?
    /// The type of room (`m.space` for a space), when it has one.
    package let roomType: String?

    /// A room from its parts.
    package init(
        id: RoomId, name: UserText?, topic: UserText?, alias: RoomAlias?, joinedMembers: Int64, worldReadable: Bool, guestsCanJoin: Bool,
        avatar: MxcUri?, joinRule: JoinRule?, roomType: String?
    ) {
        self.id = id
        self.name = name
        self.topic = topic
        self.alias = alias
        self.joinedMembers = joinedMembers
        self.worldReadable = worldReadable
        self.guestsCanJoin = guestsCanJoin
        self.avatar = avatar
        self.joinRule = joinRule
        self.roomType = roomType
    }

    /// The room a directory chunk describes.
    init(_ chunk: PublicRoomsChunk) {
        self.init(
            id: chunk.roomId, name: chunk.name.map(UserText.init), topic: chunk.topic.map(UserText.init), alias: chunk.canonicalAlias,
            joinedMembers: chunk.numJoinedMembers, worldReadable: chunk.worldReadable, guestsCanJoin: chunk.guestCanJoin,
            avatar: chunk.avatarUrl.flatMap { try? MxcUri($0) }, joinRule: chunk.joinRule.map { JoinRule(wireValue: $0) }, roomType: chunk.roomType)
    }
}

/// The room an alias points at and the servers that can take a join.
package struct ResolvedAlias: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// Servers that know the room; the first ones to try for a join.
    package let servers: [ServerName]

    /// A resolution from its parts.
    package init(room: RoomId, servers: [ServerName]) {
        self.room = room
        self.servers = servers
    }
}

/// What a room looks like before the user joins it (`room_summary.yaml`, room previews).
package struct RoomPreviewSummary: Sendable, Equatable {
    /// The room.
    package let id: RoomId
    /// Its name, when it has one.
    package let name: UserText?
    /// Its plain-text topic, when it has one.
    package let topic: UserText?
    /// Its canonical address, when it has one.
    package let alias: RoomAlias?
    /// How many members are joined.
    package let joinedMembers: Int64
    /// Whether anyone can read it without joining, which is what allows a peek.
    package let worldReadable: Bool
    /// Whether guests may join it.
    package let guestsCanJoin: Bool
    /// Its avatar, when it has one the client can address.
    package let avatar: MxcUri?
    /// Its join rule; an absent rule means a public room.
    package let joinRule: JoinRule?
    /// The rooms whose members may join a restricted room.
    package let allowedRooms: [RoomId]
    /// The type of room, when it has one.
    package let roomType: String?
    /// The room version, when the server told it.
    package let roomVersion: String?
    /// The user's own membership, when the server told it (an authenticated request does).
    package let membership: RoomPreviewMembership?

    /// A summary from its parts.
    package init(
        id: RoomId, name: UserText?, topic: UserText?, alias: RoomAlias?, joinedMembers: Int64, worldReadable: Bool, guestsCanJoin: Bool,
        avatar: MxcUri?, joinRule: JoinRule?, allowedRooms: [RoomId], roomType: String?, roomVersion: String?, membership: RoomPreviewMembership?
    ) {
        self.id = id
        self.name = name
        self.topic = topic
        self.alias = alias
        self.joinedMembers = joinedMembers
        self.worldReadable = worldReadable
        self.guestsCanJoin = guestsCanJoin
        self.avatar = avatar
        self.joinRule = joinRule
        self.allowedRooms = allowedRooms
        self.roomType = roomType
        self.roomVersion = roomVersion
        self.membership = membership
    }

    /// The summary of an answer at MSC3266's unstable path, whose room version a server may still send under the
    /// prefixed names the MSC mentions (`im.nheko.summary.room_version`, the older `im.nheko.summary.version`).
    init(unstable response: GetRoomSummaryResponse) {
        let stable = RoomPreviewSummary(response)
        let prefixed = ["im.nheko.summary.room_version", "im.nheko.summary.version"].lazy.compactMap { key -> String? in
            guard case .string(let version)? = response.extensions[JSONKey(key)] else {
                return nil
            }
            return version
        }.first
        self.init(
            id: stable.id, name: stable.name, topic: stable.topic, alias: stable.alias, joinedMembers: stable.joinedMembers,
            worldReadable: stable.worldReadable, guestsCanJoin: stable.guestsCanJoin, avatar: stable.avatar, joinRule: stable.joinRule,
            allowedRooms: stable.allowedRooms, roomType: stable.roomType, roomVersion: stable.roomVersion ?? prefixed, membership: stable.membership)
    }

    /// The summary a server's answer describes.
    init(_ response: GetRoomSummaryResponse) {
        let membership: RoomPreviewMembership? =
            switch response.membership {
            case .join?: .joined
            case .invite?: .invited
            case .knock?: .knocked
            case .leave?: .left
            case .ban?: .banned
            case .unknown?, nil: nil
            }
        self.init(
            id: response.roomId, name: response.name.map(UserText.init), topic: response.topic.map(UserText.init), alias: response.canonicalAlias,
            joinedMembers: response.numJoinedMembers, worldReadable: response.worldReadable, guestsCanJoin: response.guestCanJoin,
            avatar: response.avatarUrl.flatMap { try? MxcUri($0) }, joinRule: response.joinRule.map { JoinRule(wireValue: $0) },
            allowedRooms: response.allowedRoomIds ?? [], roomType: response.roomType, roomVersion: response.roomVersion, membership: membership)
    }
}

/// The user's own membership of a previewed room, as the server's summary states it.
package enum RoomPreviewMembership: Sendable, Hashable {
    /// Joined.
    case joined
    /// Invited.
    case invited
    /// Knocked.
    case knocked
    /// Left.
    case left
    /// Banned.
    case banned
}

/// The part of a world-readable room a peek read, held in memory only (DC 9.9): nothing of it is written to the
/// account store, so a preview never touches the room's membership epochs.
package struct RoomPeek: Sendable, Equatable {
    /// The newest events the server showed, oldest first.
    package let events: [ReceivedEvent]
    /// The room's current state events.
    package let state: [ReceivedEvent]
    /// The token to continue the peek from, with `DirectoryReader.peekNext`.
    package let end: String?

    /// A peek from its parts.
    package init(events: [ReceivedEvent], state: [ReceivedEvent], end: String?) {
        self.events = events
        self.state = state
        self.end = end
    }
}
