package import FabricCore
package import FabricJSON
package import FabricProtocol

/// Get the child events for a given parent event, with a given relType and eventType.
///
/// `GET /_matrix/client/v1/rooms/{roomId}/relations/{eventId}/{relType}/{eventType}`
package struct GetRelatingEventsWithRelTypeAndEventType: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetRelatingEventsWithRelTypeAndEventTypeResponse
    /// The operation.
    package static let operation = OperationID.getRelatingEventsWithRelTypeAndEventType
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.pagination
    /// The prefix family of the path.
    package static let base = APIBase.clientV1
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/rooms/{roomId}/relations/{eventId}/{relType}/{eventType}"

    /// The ID of the room containing the parent event.
    package let roomId: RoomId

    /// The ID of the parent event whose child events are to be returned.
    package let eventId: EventId

    /// The relationship type to search for.
    package let relType: String

    /// The event type of child events to search for.
    package let eventType: EventType

    /// The pagination token to start returning results from. If not supplied, results start at the most
    /// recent topological event known to the server.
    package let from: PaginationToken?

    /// The pagination token to stop returning results at. If not supplied, results continue up to limit or
    /// until there are no more events.
    package let to: PaginationToken?

    /// The maximum number of results to return in a single chunk. The server can and should apply a maximum
    /// value to this parameter to avoid large responses.
    package let limit: Int64?

    /// Optional (default b) direction to return events from. If this is set to f, events will be returned in
    /// chronological order starting at from. If it is set to b, events will be returned in *reverse*
    /// chronological order, again starting at from.
    package let dir: GetRelatingEventsWithRelTypeAndEventTypeDir?

    /// Whether to additionally include events which only relate indirectly to the given event, i.e. events
    /// related to the given event via two or more direct relationships.
    package let recurse: Bool?

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomId: RoomId,
        eventId: EventId,
        relType: String,
        eventType: EventType,
        from: PaginationToken? = nil,
        to: PaginationToken? = nil,
        limit: Int64? = nil,
        dir: GetRelatingEventsWithRelTypeAndEventTypeDir? = nil,
        recurse: Bool? = nil
    ) {
        self.roomId = roomId
        self.eventId = eventId
        self.relType = relType
        self.eventType = eventType
        self.from = from
        self.to = to
        self.limit = limit
        self.dir = dir
        self.recurse = recurse
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("rooms"),
                .parameter(roomId.rawValue),
                .literal("relations"),
                .parameter(eventId.rawValue),
                .parameter(relType),
                .parameter(eventType.rawValue),
            ])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            from.map { QueryItem(name: "from", value: $0.rawValue) },
            to.map { QueryItem(name: "to", value: $0.rawValue) },
            limit.map { QueryItem(name: "limit", value: String($0)) },
            dir.map { QueryItem(name: "dir", value: $0.wireValue) },
            recurse.map { QueryItem(name: "recurse", value: $0 ? "true" : "false") }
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

/// A JSON object defined by the specification (GetRelatingEventsWithRelTypeAndEventTypeResponse).
package struct GetRelatingEventsWithRelTypeAndEventTypeResponse: JSONCodable, Equatable {
    /// An opaque string representing a pagination token. The absence of this token means there are no more
    /// results to fetch and the client should stop paginating.
    package let nextBatch: String?

    /// An opaque string representing a pagination token. The absence of this token means this is the start of
    /// the result set, i.e. this is the first batch/page.
    package let prevBatch: String?

    /// If the recurse parameter was supplied by the client, this response field is mandatory and gives the
    /// actual depth to which the server recursed. If the client did not specify the recurse parameter, this
    /// field must be absent.
    package let recursionDepth: Int64?

    /// The child events of the requested event, ordered topologically most-recent first. The events returned
    /// will match the relType and eventType supplied in the URL.
    package let chunk: [ReceivedEvent]

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        nextBatch: String? = nil,
        prevBatch: String? = nil,
        recursionDepth: Int64? = nil,
        chunk: [ReceivedEvent],
        extensions: JSONObject = JSONObject()
    ) {
        self.nextBatch = nextBatch
        self.prevBatch = prevBatch
        self.recursionDepth = recursionDepth
        self.chunk = chunk
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        nextBatch = try json.decodeOptional(String.self, at: "next_batch")
        prevBatch = try json.decodeOptional(String.self, at: "prev_batch")
        recursionDepth = try json.decodeOptional(Int64.self, at: "recursion_depth")
        chunk = try json.decode([ReceivedEvent].self, at: "chunk")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                nextBatch.map { JSONObject.Member(key: "next_batch", value: $0.jsonValue()) },
                prevBatch.map { JSONObject.Member(key: "prev_batch", value: $0.jsonValue()) },
                recursionDepth.map { JSONObject.Member(key: "recursion_depth", value: $0.jsonValue()) },
                JSONObject.Member(key: "chunk", value: chunk.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["next_batch", "prev_batch", "recursion_depth", "chunk"]
}

/// The values of the GetRelatingEventsWithRelTypeAndEventTypeDir field; other values are kept verbatim.
package enum GetRelatingEventsWithRelTypeAndEventTypeDir: OpenStringEnum {
    /// `b`.
    case b
    /// `f`.
    case f
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [GetRelatingEventsWithRelTypeAndEventTypeDir] { [.b, .f] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .b: "b"
        case .f: "f"
        case .unknown(let value): value
        }
    }
}
