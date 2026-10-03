package import FabricCore
package import FabricJSON

/// Unban a user from the room.
///
/// `POST /_matrix/client/v3/rooms/{roomId}/unban`
package struct Unban: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JSONObject
    /// The operation.
    package static let operation = OperationID.unban
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.idempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.send
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/rooms/{roomId}/unban"

    /// The room identifier (not alias) from which the user should be unbanned.
    package let roomId: RoomId

    /// The JSON request body.
    package let request: UnbanRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomId: RoomId,
        request: UnbanRequest
    ) {
        self.roomId = roomId
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("rooms"),
                .parameter(roomId.rawValue),
                .literal("unban"),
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

/// A JSON object defined by the specification (UnbanRequest).
package struct UnbanRequest: JSONCodable, Equatable {
    /// The fully qualified user ID of the user being unbanned.
    package let userId: UserId

    /// Optional reason to be included as the reason on the subsequent membership event.
    package let reason: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        userId: UserId,
        reason: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.userId = userId
        self.reason = reason
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        userId = try json.decode(UserId.self, at: "user_id")
        reason = try json.decodeOptional(String.self, at: "reason")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "user_id", value: userId.jsonValue()),
                reason.map { JSONObject.Member(key: "reason", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["user_id", "reason"]
}
