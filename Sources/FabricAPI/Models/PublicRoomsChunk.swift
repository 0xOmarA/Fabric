package import FabricCore
package import FabricJSON

/// A JSON object defined by the specification (PublicRoomsChunk).
package struct PublicRoomsChunk: JSONCodable, Equatable {
    /// The canonical alias of the room, if any.
    package let canonicalAlias: RoomAlias?

    /// The name of the room, if any.
    package let name: String?

    /// The number of members joined to the room.
    package let numJoinedMembers: Int64

    /// The ID of the room.
    package let roomId: RoomId

    /// The plain text topic of the room. Omitted if no text/plain mimetype exists in m.room.topic.
    package let topic: String?

    /// Whether the room may be viewed by users without joining.
    package let worldReadable: Bool

    /// Whether guest users may join the room and participate in it. If they can, they will be subject to
    /// ordinary power level rules like any other user.
    package let guestCanJoin: Bool

    /// The URL for the room's avatar, if one is set.
    package let avatarUrl: String?

    /// The room's join rule. When not present, the room is assumed to be public.
    package let joinRule: String?

    /// The type of room (from m.room.create), if any.
    package let roomType: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        canonicalAlias: RoomAlias? = nil,
        name: String? = nil,
        numJoinedMembers: Int64,
        roomId: RoomId,
        topic: String? = nil,
        worldReadable: Bool,
        guestCanJoin: Bool,
        avatarUrl: String? = nil,
        joinRule: String? = nil,
        roomType: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.canonicalAlias = canonicalAlias
        self.name = name
        self.numJoinedMembers = numJoinedMembers
        self.roomId = roomId
        self.topic = topic
        self.worldReadable = worldReadable
        self.guestCanJoin = guestCanJoin
        self.avatarUrl = avatarUrl
        self.joinRule = joinRule
        self.roomType = roomType
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        canonicalAlias = try json.decodeOptional(RoomAlias.self, at: "canonical_alias")
        name = try json.decodeOptional(String.self, at: "name")
        numJoinedMembers = try json.decode(Int64.self, at: "num_joined_members")
        roomId = try json.decode(RoomId.self, at: "room_id")
        topic = try json.decodeOptional(String.self, at: "topic")
        worldReadable = try json.decode(Bool.self, at: "world_readable")
        guestCanJoin = try json.decode(Bool.self, at: "guest_can_join")
        avatarUrl = try json.decodeOptional(String.self, at: "avatar_url")
        joinRule = try json.decodeOptional(String.self, at: "join_rule")
        roomType = try json.decodeOptional(String.self, at: "room_type")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                canonicalAlias.map { JSONObject.Member(key: "canonical_alias", value: $0.jsonValue()) },
                name.map { JSONObject.Member(key: "name", value: $0.jsonValue()) },
                JSONObject.Member(key: "num_joined_members", value: numJoinedMembers.jsonValue()),
                JSONObject.Member(key: "room_id", value: roomId.jsonValue()),
                topic.map { JSONObject.Member(key: "topic", value: $0.jsonValue()) },
                JSONObject.Member(key: "world_readable", value: worldReadable.jsonValue()),
                JSONObject.Member(key: "guest_can_join", value: guestCanJoin.jsonValue()),
                avatarUrl.map { JSONObject.Member(key: "avatar_url", value: $0.jsonValue()) },
                joinRule.map { JSONObject.Member(key: "join_rule", value: $0.jsonValue()) },
                roomType.map { JSONObject.Member(key: "room_type", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["canonical_alias", "name", "num_joined_members", "room_id", "topic", "world_readable", "guest_can_join", "avatar_url", "join_rule", "room_type"]
}
