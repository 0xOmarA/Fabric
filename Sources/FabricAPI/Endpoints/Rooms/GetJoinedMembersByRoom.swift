package import FabricCore
package import FabricJSON

/// Gets the list of currently joined users and their profile data.
///
/// `GET /_matrix/client/v3/rooms/{roomId}/joined_members`
package struct GetJoinedMembersByRoom: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetJoinedMembersByRoomResponse
    /// The operation.
    package static let operation = OperationID.getJoinedMembersByRoom
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.fetch
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/rooms/{roomId}/joined_members"

    /// The room to get the members of.
    package let roomId: RoomId

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomId: RoomId
    ) {
        self.roomId = roomId
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("rooms"),
                .parameter(roomId.rawValue),
                .literal("joined_members"),
            ])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        []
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

/// A JSON object defined by the specification (GetJoinedMembersByRoomResponseJoinedValue).
package struct GetJoinedMembersByRoomResponseJoinedValue: JSONCodable, Equatable {
    /// The display name of the user this object is representing.
    package let displayName: String?

    /// The avatar of the user this object is representing, as an mxc:// URI.
    package let avatarUrl: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        displayName: String? = nil,
        avatarUrl: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.displayName = displayName
        self.avatarUrl = avatarUrl
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        displayName = try json.decodeOptional(String.self, at: "display_name")
        avatarUrl = try json.decodeOptional(String.self, at: "avatar_url")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                displayName.map { JSONObject.Member(key: "display_name", value: $0.jsonValue()) },
                avatarUrl.map { JSONObject.Member(key: "avatar_url", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["display_name", "avatar_url"]
}

/// A JSON object defined by the specification (GetJoinedMembersByRoomResponse).
package struct GetJoinedMembersByRoomResponse: JSONCodable, Equatable {
    /// A map from user ID to a RoomMember object.
    package let joined: JSONMap<GetJoinedMembersByRoomResponseJoinedValue>?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        joined: JSONMap<GetJoinedMembersByRoomResponseJoinedValue>? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.joined = joined
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        joined = try json.decodeOptional(JSONMap<GetJoinedMembersByRoomResponseJoinedValue>.self, at: "joined")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                joined.map { JSONObject.Member(key: "joined", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["joined"]
}
