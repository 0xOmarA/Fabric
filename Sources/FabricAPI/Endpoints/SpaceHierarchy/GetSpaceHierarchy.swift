package import FabricCore
package import FabricJSON

/// Retrieve a portion of a space tree.
///
/// `GET /_matrix/client/v1/rooms/{roomId}/hierarchy`
///
/// Added in Matrix v1.2.
package struct GetSpaceHierarchy: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetSpaceHierarchyResponse
    /// The operation.
    package static let operation = OperationID.getSpaceHierarchy
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.fetch
    /// The prefix family of the path.
    package static let base = APIBase.clientV1
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/rooms/{roomId}/hierarchy"

    /// The room ID of the space to get a hierarchy for.
    package let roomId: RoomId

    /// Optional (default false) flag to indicate whether or not the server should only consider suggested
    /// rooms. Suggested rooms are annotated in their m.space.child event contents.
    package let suggestedOnly: Bool?

    /// Optional limit for the maximum number of rooms to include per response. Must be an integer greater
    /// than zero.
    package let limit: Int64?

    /// Optional limit for how far to go into the space. Must be a non-negative integer.
    package let maxDepth: Int64?

    /// A pagination token from a previous result. If specified, max_depth and suggested_only cannot be
    /// changed from the first request.
    package let from: PaginationToken?

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomId: RoomId,
        suggestedOnly: Bool? = nil,
        limit: Int64? = nil,
        maxDepth: Int64? = nil,
        from: PaginationToken? = nil
    ) {
        self.roomId = roomId
        self.suggestedOnly = suggestedOnly
        self.limit = limit
        self.maxDepth = maxDepth
        self.from = from
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("rooms"),
                .parameter(roomId.rawValue),
                .literal("hierarchy"),
            ])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            suggestedOnly.map { QueryItem(name: "suggested_only", value: $0 ? "true" : "false") },
            limit.map { QueryItem(name: "limit", value: String($0)) },
            maxDepth.map { QueryItem(name: "max_depth", value: String($0)) },
            from.map { QueryItem(name: "from", value: $0.rawValue) }
        ] as [QueryItem?]).compactMap(\.self)
    }

    /// The request body.
    package var body: RequestBody {
        .none
    }

    /// The first-byte and idle deadlines of the request.
    package var timeout: TimeoutProfile {
        .standard
    }

    /// Decodes the success response.
    package static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> Response {
        try ResponseDecoding.decode(Response.self, from: response)
    }
}

/// A JSON object defined by the specification (GetSpaceHierarchyResponseRooms).
package struct GetSpaceHierarchyResponseRooms: JSONCodable, Equatable {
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

    /// The room_type member.
    package let roomType: JSONValue?

    /// The allowed_room_ids member.
    package let allowedRoomIds: JSONValue?

    /// The encryption member.
    package let encryption: JSONValue?

    /// The room_version member.
    package let roomVersion: JSONValue?

    /// The m.space.child events of the space-room, represented as Stripped State Events with an added
    /// origin_server_ts key.
    package let childrenState: [JSONValue]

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
        roomType: JSONValue? = nil,
        allowedRoomIds: JSONValue? = nil,
        encryption: JSONValue? = nil,
        roomVersion: JSONValue? = nil,
        childrenState: [JSONValue],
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
        self.allowedRoomIds = allowedRoomIds
        self.encryption = encryption
        self.roomVersion = roomVersion
        self.childrenState = childrenState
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
        roomType = try json.decodeOptional(JSONValue.self, at: "room_type")
        allowedRoomIds = try json.decodeOptional(JSONValue.self, at: "allowed_room_ids")
        encryption = try json.decodeOptional(JSONValue.self, at: "encryption")
        roomVersion = try json.decodeOptional(JSONValue.self, at: "room_version")
        childrenState = try json.decode([JSONValue].self, at: "children_state")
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
                allowedRoomIds.map { JSONObject.Member(key: "allowed_room_ids", value: $0.jsonValue()) },
                encryption.map { JSONObject.Member(key: "encryption", value: $0.jsonValue()) },
                roomVersion.map { JSONObject.Member(key: "room_version", value: $0.jsonValue()) },
                JSONObject.Member(key: "children_state", value: childrenState.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["canonical_alias", "name", "num_joined_members", "room_id", "topic", "world_readable", "guest_can_join", "avatar_url", "join_rule", "room_type", "allowed_room_ids", "encryption", "room_version", "children_state"]
}

/// A JSON object defined by the specification (GetSpaceHierarchyResponse).
package struct GetSpaceHierarchyResponse: JSONCodable, Equatable {
    /// The rooms for the current page, with the current filters.
    package let rooms: [GetSpaceHierarchyResponseRooms]

    /// A token to supply to from to keep paginating the responses. Not present when there are no further
    /// results.
    package let nextBatch: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        rooms: [GetSpaceHierarchyResponseRooms],
        nextBatch: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.rooms = rooms
        self.nextBatch = nextBatch
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        rooms = try json.decode([GetSpaceHierarchyResponseRooms].self, at: "rooms")
        nextBatch = try json.decodeOptional(String.self, at: "next_batch")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "rooms", value: rooms.jsonValue()),
                nextBatch.map { JSONObject.Member(key: "next_batch", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["rooms", "next_batch"]
}
