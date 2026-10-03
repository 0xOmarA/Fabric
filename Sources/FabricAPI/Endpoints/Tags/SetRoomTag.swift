package import FabricCore
package import FabricJSON

/// Add a tag to a room.
///
/// `PUT /_matrix/client/v3/user/{userId}/rooms/{roomId}/tags/{tag}`
package struct SetRoomTag: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JSONObject
    /// The operation.
    package static let operation = OperationID.setRoomTag
    /// The HTTP method.
    package static let method = HTTPMethod.put
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.idempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.send
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/user/{userId}/rooms/{roomId}/tags/{tag}"

    /// The id of the user to add a tag for. The access token must be authorised to make requests for this
    /// user ID.
    package let userId: UserId

    /// The ID of the room to add a tag to.
    package let roomId: RoomId

    /// The tag to add.
    package let tag: String

    /// The JSON request body.
    package let request: RoomTagEntry

    /// Creates the request; a missing required parameter does not compile.
    package init(
        userId: UserId,
        roomId: RoomId,
        tag: String,
        request: RoomTagEntry = RoomTagEntry()
    ) {
        self.userId = userId
        self.roomId = roomId
        self.tag = tag
        self.request = request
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
                .parameter(tag),
            ])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        []
    }

    /// The request body.
    package var body: RequestBody {
        .json(EncodedJSON(request.jsonValue()))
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
