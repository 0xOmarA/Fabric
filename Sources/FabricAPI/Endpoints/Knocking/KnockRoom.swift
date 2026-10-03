package import FabricCore
package import FabricJSON

/// Knock on a room, requesting permission to join.
///
/// `POST /_matrix/client/v3/knock/{roomIdOrAlias}`
///
/// Added in Matrix v1.1.
package struct KnockRoom: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = KnockRoomResponse
    /// The operation.
    package static let operation = OperationID.knockRoom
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
    package static let pathTemplate = "/knock/{roomIdOrAlias}"

    /// The room identifier or alias to knock upon.
    package let roomIdOrAlias: RoomOrAlias

    /// The servers to attempt to knock on the room through. One of the servers must be participating in the
    /// room.
    package let via: [ServerName]?

    /// The JSON request body.
    package let request: KnockRoomRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomIdOrAlias: RoomOrAlias,
        via: [ServerName]? = nil,
        request: KnockRoomRequest = KnockRoomRequest()
    ) {
        self.roomIdOrAlias = roomIdOrAlias
        self.via = via
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("knock"), .parameter(roomIdOrAlias.rawValue)])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        [QueryItem]() +
            (via ?? []).map { QueryItem(name: "via", value: $0.rawValue) }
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

/// A JSON object defined by the specification (KnockRoomRequest).
package struct KnockRoomRequest: JSONCodable, Equatable {
    /// Optional reason to be included as the reason on the subsequent membership event.
    package let reason: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        reason: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.reason = reason
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        reason = try json.decodeOptional(String.self, at: "reason")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                reason.map { JSONObject.Member(key: "reason", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["reason"]
}

/// A JSON object defined by the specification (KnockRoomResponse).
package struct KnockRoomResponse: JSONCodable, Equatable {
    /// The knocked room ID.
    package let roomId: RoomId

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        roomId: RoomId,
        extensions: JSONObject = JSONObject()
    ) {
        self.roomId = roomId
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        roomId = try json.decode(RoomId.self, at: "room_id")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "room_id", value: roomId.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["room_id"]
}
