package import FabricCore
package import FabricJSON
package import FabricProtocol

/// Get a list of events for this room
///
/// `GET /_matrix/client/v3/rooms/{roomId}/messages`
package struct GetRoomEvents: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetRoomEventsResponse
    /// The operation.
    package static let operation = OperationID.getRoomEvents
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
    package static let pathTemplate = "/rooms/{roomId}/messages"

    /// The room to get events from.
    package let roomId: RoomId

    /// The direction to return events from. If this is set to f, events will be returned in chronological
    /// order starting at from. If it is set to b, events will be returned in *reverse* chronological order,
    /// again starting at from.
    package let dir: GetRoomEventsDir

    /// The token to start returning events from. This token can be obtained from a prev_batch or next_batch
    /// token returned by the /sync endpoint, or from an end token returned by a previous request to this
    /// endpoint.
    package let from: PaginationToken?

    /// The token to stop returning events at. This token can be obtained from a prev_batch or next_batch
    /// token returned by the /sync endpoint, or from an end token returned by a previous request to this
    /// endpoint.
    package let to: PaginationToken?

    /// The maximum number of events to return. Default: 10.
    package let limit: Int64?

    /// A JSON RoomEventFilter to filter returned events with.
    package let filter: String?

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomId: RoomId,
        dir: GetRoomEventsDir,
        from: PaginationToken? = nil,
        to: PaginationToken? = nil,
        limit: Int64? = nil,
        filter: String? = nil
    ) {
        self.roomId = roomId
        self.dir = dir
        self.from = from
        self.to = to
        self.limit = limit
        self.filter = filter
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("rooms"),
                .parameter(roomId.rawValue),
                .literal("messages"),
            ])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            QueryItem(name: "dir", value: dir.wireValue),
            from.map { QueryItem(name: "from", value: $0.rawValue) },
            to.map { QueryItem(name: "to", value: $0.rawValue) },
            limit.map { QueryItem(name: "limit", value: String($0)) },
            filter.map { QueryItem(name: "filter", value: $0) }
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

/// A list of messages with a new token to request more.
package struct GetRoomEventsResponse: JSONCodable, Equatable {
    /// A token corresponding to the start of chunk. This will be the same as the value given in from.
    package let start: String

    /// A token corresponding to the end of chunk. This token can be passed back to this endpoint to request
    /// further events.
    package let end: String?

    /// A list of room events. The order depends on the dir parameter. For dir=b events will be in
    /// reverse-chronological order, for dir=f in chronological order. (The exact definition of chronological
    /// is dependent on the server implementation.)
    package let chunk: [ReceivedEvent]

    /// A list of state events relevant to showing the chunk. For example, if lazy_load_members is enabled in
    /// the filter then this may contain the membership events for the senders of events in the chunk.
    package let state: [ReceivedEvent]?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        start: String,
        end: String? = nil,
        chunk: [ReceivedEvent],
        state: [ReceivedEvent]? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.start = start
        self.end = end
        self.chunk = chunk
        self.state = state
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        start = try json.decode(String.self, at: "start")
        end = try json.decodeOptional(String.self, at: "end")
        chunk = try json.decode([ReceivedEvent].self, at: "chunk")
        state = try json.decodeOptional([ReceivedEvent].self, at: "state")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "start", value: start.jsonValue()),
                end.map { JSONObject.Member(key: "end", value: $0.jsonValue()) },
                JSONObject.Member(key: "chunk", value: chunk.jsonValue()),
                state.map { JSONObject.Member(key: "state", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["start", "end", "chunk", "state"]
}

/// The values of the GetRoomEventsDir field; other values are kept verbatim.
package enum GetRoomEventsDir: OpenStringEnum {
    /// `b`.
    case b
    /// `f`.
    case f
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [GetRoomEventsDir] { [.b, .f] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .b: "b"
        case .f: "f"
        case .unknown(let value): value
        }
    }
}
