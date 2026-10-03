package import FabricCore
package import FabricJSON

/// Informs the server that the user has started or stopped typing.
///
/// `PUT /_matrix/client/v3/rooms/{roomId}/typing/{userId}`
package struct SetTyping: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JSONObject
    /// The operation.
    package static let operation = OperationID.setTyping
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
    package static let pathTemplate = "/rooms/{roomId}/typing/{userId}"

    /// The user who has started to type.
    package let userId: UserId

    /// The room in which the user is typing.
    package let roomId: RoomId

    /// The JSON request body.
    package let request: SetTypingRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        userId: UserId,
        roomId: RoomId,
        request: SetTypingRequest
    ) {
        self.userId = userId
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
                .literal("typing"),
                .parameter(userId.rawValue),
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

/// A JSON object defined by the specification (SetTypingRequest).
package struct SetTypingRequest: JSONCodable, Equatable {
    /// Whether the user is typing or not. If false, the timeout key can be omitted.
    package let typing: Bool

    /// The length of time in milliseconds to mark this user as typing.
    package let timeoutValue: Int64?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        typing: Bool,
        timeoutValue: Int64? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.typing = typing
        self.timeoutValue = timeoutValue
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        typing = try json.decode(Bool.self, at: "typing")
        timeoutValue = try json.decodeOptional(Int64.self, at: "timeout")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "typing", value: typing.jsonValue()),
                timeoutValue.map { JSONObject.Member(key: "timeout", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["typing", "timeout"]
}
