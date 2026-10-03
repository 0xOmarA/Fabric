package import FabricCore
package import FabricJSON
package import FabricProtocol

/// Retrieves a summary for a room.
///
/// `GET /_matrix/client/v1/room_summary/{roomIdOrAlias}`
///
/// Added in Matrix v1.15.
package struct GetRoomSummary: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetRoomSummaryResponse
    /// The operation.
    package static let operation = OperationID.getRoomSummary
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.optionalToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.fetch
    /// The prefix family of the path.
    package static let base = APIBase.clientV1
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/room_summary/{roomIdOrAlias}"

    /// The room identifier or alias to summarise.
    package let roomIdOrAlias: RoomOrAlias

    /// The servers to attempt to request the summary from when the local server cannot generate it (for
    /// instance, because it has no local user in the room).
    package let via: [ServerName]?

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomIdOrAlias: RoomOrAlias,
        via: [ServerName]? = nil
    ) {
        self.roomIdOrAlias = roomIdOrAlias
        self.via = via
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("room_summary"),
                .parameter(roomIdOrAlias.rawValue),
            ])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        [QueryItem]() +
            (via ?? []).map { QueryItem(name: "via", value: $0.rawValue) }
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

/// A summary of the room.
package struct GetRoomSummaryResponse: JSONCodable, Equatable {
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

    /// If the room is a restricted room, these are the room IDs which are specified by the join rules. Empty
    /// or omitted otherwise.
    package let allowedRoomIds: [RoomId]?

    /// The encryption algorithm to be used to encrypt messages sent in the room.
    package let encryption: GetRoomSummaryResponseEncryption?

    /// The version of the room.
    package let roomVersion: String?

    /// The membership state of the user if the user is joined to the room. Absent if the API was called
    /// unauthenticated.
    package let membership: GetRoomSummaryResponseMembership?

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
        allowedRoomIds: [RoomId]? = nil,
        encryption: GetRoomSummaryResponseEncryption? = nil,
        roomVersion: String? = nil,
        membership: GetRoomSummaryResponseMembership? = nil,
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
        self.membership = membership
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
        allowedRoomIds = try json.decodeOptional([RoomId].self, at: "allowed_room_ids")
        encryption = try json.decodeOptional(GetRoomSummaryResponseEncryption.self, at: "encryption")
        roomVersion = try json.decodeOptional(String.self, at: "room_version")
        membership = try json.decodeOptional(GetRoomSummaryResponseMembership.self, at: "membership")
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
                membership.map { JSONObject.Member(key: "membership", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["canonical_alias", "name", "num_joined_members", "room_id", "topic", "world_readable", "guest_can_join", "avatar_url", "join_rule", "room_type", "allowed_room_ids", "encryption", "room_version", "membership"]
}

/// The encryption algorithm to be used to encrypt messages sent in the room.
package enum GetRoomSummaryResponseEncryption: OpenStringEnum {
    /// `m.megolm.v1.aes-sha2`.
    case mMegolmV1AesSha2
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [GetRoomSummaryResponseEncryption] { [.mMegolmV1AesSha2] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .mMegolmV1AesSha2: "m.megolm.v1.aes-sha2"
        case .unknown(let value): value
        }
    }
}

/// The membership state of the user if the user is joined to the room. Absent if the API was called
/// unauthenticated.
package enum GetRoomSummaryResponseMembership: OpenStringEnum {
    /// `invite`.
    case invite
    /// `join`.
    case join
    /// `knock`.
    case knock
    /// `leave`.
    case leave
    /// `ban`.
    case ban
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [GetRoomSummaryResponseMembership] { [.invite, .join, .knock, .leave, .ban] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .invite: "invite"
        case .join: "join"
        case .knock: "knock"
        case .leave: "leave"
        case .ban: "ban"
        case .unknown(let value): value
        }
    }
}
