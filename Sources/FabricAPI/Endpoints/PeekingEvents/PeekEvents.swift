package import FabricCore
package import FabricJSON

/// Listen on the event stream of a particular room.
///
/// `GET /_matrix/client/v3/events`
package struct PeekEvents: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = PeekEventsResponse
    /// The operation.
    package static let operation = OperationID.peekEvents
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.pagination
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/events"

    /// The room ID for which events should be returned.
    package let roomId: RoomId

    /// The token to stream from. This token is either from a previous request to this API or from the initial
    /// sync API.
    package let from: String?

    /// The maximum time in milliseconds to wait for an event.
    package let serverTimeout: Duration?

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomId: RoomId,
        from: String? = nil,
        serverTimeout: Duration? = nil
    ) {
        self.roomId = roomId
        self.from = from
        self.serverTimeout = serverTimeout
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("events")])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            QueryItem(name: "room_id", value: roomId.rawValue),
            from.map { QueryItem(name: "from", value: $0) },
            serverTimeout.map { QueryItem(name: "timeout", value: String($0.wholeMilliseconds)) }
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

/// A JSON object defined by the specification (PeekEventsResponse).
package struct PeekEventsResponse: JSONCodable, Equatable {
    /// A token which correlates to the first value in chunk. This is usually the same token supplied to
    /// from=.
    package let start: String?

    /// A token which correlates to the last value in chunk. This token should be used in the next request to
    /// /events.
    package let end: String?

    /// An array of events.
    package let chunk: [ReceivedEvent]?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        start: String? = nil,
        end: String? = nil,
        chunk: [ReceivedEvent]? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.start = start
        self.end = end
        self.chunk = chunk
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        start = try json.decodeOptional(String.self, at: "start")
        end = try json.decodeOptional(String.self, at: "end")
        chunk = try json.decodeOptional([ReceivedEvent].self, at: "chunk")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                start.map { JSONObject.Member(key: "start", value: $0.jsonValue()) },
                end.map { JSONObject.Member(key: "end", value: $0.jsonValue()) },
                chunk.map { JSONObject.Member(key: "chunk", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["start", "end", "chunk"]
}
