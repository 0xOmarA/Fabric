package import FabricCore
package import FabricJSON

/// Get the room ID corresponding to this room alias.
///
/// `GET /_matrix/client/v3/directory/room/{roomAlias}`
package struct GetRoomIdByAlias: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetRoomIdByAliasResponse
    /// The operation.
    package static let operation = OperationID.getRoomIdByAlias
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.none
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.fetch
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/directory/room/{roomAlias}"

    /// The room alias. Its format is defined in the appendices.
    package let roomAlias: RoomAlias

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomAlias: RoomAlias
    ) {
        self.roomAlias = roomAlias
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("directory"),
                .literal("room"),
                .parameter(roomAlias.rawValue),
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

/// A JSON object defined by the specification (GetRoomIdByAliasResponse).
package struct GetRoomIdByAliasResponse: JSONCodable, Equatable {
    /// The room ID for this room alias.
    package let roomId: RoomId?

    /// A list of servers that are aware of this room alias.
    package let servers: [ServerName]?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        roomId: RoomId? = nil,
        servers: [ServerName]? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.roomId = roomId
        self.servers = servers
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        roomId = try json.decodeOptional(RoomId.self, at: "room_id")
        servers = try json.decodeOptional([ServerName].self, at: "servers")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                roomId.map { JSONObject.Member(key: "room_id", value: $0.jsonValue()) },
                servers.map { JSONObject.Member(key: "servers", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["room_id", "servers"]
}
