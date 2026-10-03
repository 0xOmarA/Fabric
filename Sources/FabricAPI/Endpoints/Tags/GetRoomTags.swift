package import FabricCore
package import FabricJSON

/// List the tags for a room.
///
/// `GET /_matrix/client/v3/user/{userId}/rooms/{roomId}/tags`
package struct GetRoomTags: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetRoomTagsResponse
    /// The operation.
    package static let operation = OperationID.getRoomTags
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
    package static let pathTemplate = "/user/{userId}/rooms/{roomId}/tags"

    /// The id of the user to get tags for. The access token must be authorised to make requests for this user
    /// ID.
    package let userId: UserId

    /// The ID of the room to get tags for.
    package let roomId: RoomId

    /// Creates the request; a missing required parameter does not compile.
    package init(
        userId: UserId,
        roomId: RoomId
    ) {
        self.userId = userId
        self.roomId = roomId
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("user"),
                .parameter(userId.rawValue),
                .literal("rooms"),
                .parameter(roomId.rawValue),
                .literal("tags"),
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

/// A JSON object defined by the specification (GetRoomTagsResponse).
package struct GetRoomTagsResponse: JSONCodable, Equatable {
    /// The tags member.
    package let tags: JSONMap<RoomTagEntry>?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        tags: JSONMap<RoomTagEntry>? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.tags = tags
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        tags = try json.decodeOptional(JSONMap<RoomTagEntry>.self, at: "tags")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                tags.map { JSONObject.Member(key: "tags", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["tags"]
}
