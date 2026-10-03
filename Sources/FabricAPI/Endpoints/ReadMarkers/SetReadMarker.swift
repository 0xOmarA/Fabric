package import FabricCore
package import FabricJSON

/// Set the position of the read marker for a room.
///
/// `POST /_matrix/client/v3/rooms/{roomId}/read_markers`
package struct SetReadMarker: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JSONObject
    /// The operation.
    package static let operation = OperationID.setReadMarker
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
    package static let pathTemplate = "/rooms/{roomId}/read_markers"

    /// The room ID to set the read marker in for the user.
    package let roomId: RoomId

    /// The JSON request body.
    package let request: SetReadMarkerRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomId: RoomId,
        request: SetReadMarkerRequest = SetReadMarkerRequest()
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
                .literal("read_markers"),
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

/// A JSON object defined by the specification (SetReadMarkerRequest).
package struct SetReadMarkerRequest: JSONCodable, Equatable {
    /// The event ID the read marker should be located at. The event MUST belong to the room.
    package let mFullyRead: String?

    /// The event ID to set the read receipt location at. This is equivalent to calling
    /// /receipt/m.read/$elsewhere:example.org and is provided here to save that extra call.
    package let mRead: String?

    /// The event ID to set the *private* read receipt location at. This equivalent to calling
    /// /receipt/m.read.private/$elsewhere:example.org and is provided here to save that extra call.
    package let mReadPrivate: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        mFullyRead: String? = nil,
        mRead: String? = nil,
        mReadPrivate: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.mFullyRead = mFullyRead
        self.mRead = mRead
        self.mReadPrivate = mReadPrivate
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        mFullyRead = try json.decodeOptional(String.self, at: "m.fully_read")
        mRead = try json.decodeOptional(String.self, at: "m.read")
        mReadPrivate = try json.decodeOptional(String.self, at: "m.read.private")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                mFullyRead.map { JSONObject.Member(key: "m.fully_read", value: $0.jsonValue()) },
                mRead.map { JSONObject.Member(key: "m.read", value: $0.jsonValue()) },
                mReadPrivate.map { JSONObject.Member(key: "m.read.private", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["m.fully_read", "m.read", "m.read.private"]
}
