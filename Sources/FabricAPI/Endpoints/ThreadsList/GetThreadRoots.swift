package import FabricCore
package import FabricJSON
package import FabricProtocol

/// Fetches a list of the threads in a room.
///
/// `GET /_matrix/client/v1/rooms/{roomId}/threads`
///
/// Added in Matrix v1.4.
package struct GetThreadRoots: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetThreadRootsResponse
    /// The operation.
    package static let operation = OperationID.getThreadRoots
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
    package static let pathTemplate = "/rooms/{roomId}/threads"

    /// The room ID where the thread roots are located.
    package let roomId: RoomId

    /// Optional (default all) flag to denote which thread roots are of interest to the caller. When all, all
    /// thread roots found in the room are returned. When participated, only thread roots for threads the user
    /// has participated in will be returned.
    package let include: GetThreadRootsInclude?

    /// Optional limit for the maximum number of thread roots to include per response. Must be an integer
    /// greater than zero.
    package let limit: Int64?

    /// A pagination token from a previous result. When not provided, the server starts paginating from the
    /// most recent event visible to the user (as per history visibility rules; topologically).
    package let from: PaginationToken?

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomId: RoomId,
        include: GetThreadRootsInclude? = nil,
        limit: Int64? = nil,
        from: PaginationToken? = nil
    ) {
        self.roomId = roomId
        self.include = include
        self.limit = limit
        self.from = from
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("rooms"),
                .parameter(roomId.rawValue),
                .literal("threads"),
            ])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            include.map { QueryItem(name: "include", value: $0.wireValue) },
            limit.map { QueryItem(name: "limit", value: String($0)) },
            from.map { QueryItem(name: "from", value: $0.rawValue) }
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

/// A JSON object defined by the specification (GetThreadRootsResponse).
package struct GetThreadRootsResponse: JSONCodable, Equatable {
    /// The thread roots, ordered by the latest_event in each event's aggregated children. All events returned
    /// include bundled aggregations.
    package let chunk: [ReceivedEvent]

    /// A token to supply to from to keep paginating the responses. Not present when there are no further
    /// results.
    package let nextBatch: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        chunk: [ReceivedEvent],
        nextBatch: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.chunk = chunk
        self.nextBatch = nextBatch
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        chunk = try json.decode([ReceivedEvent].self, at: "chunk")
        nextBatch = try json.decodeOptional(String.self, at: "next_batch")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "chunk", value: chunk.jsonValue()),
                nextBatch.map { JSONObject.Member(key: "next_batch", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["chunk", "next_batch"]
}

/// The values of the GetThreadRootsInclude field; other values are kept verbatim.
package enum GetThreadRootsInclude: OpenStringEnum {
    /// `all`.
    case all
    /// `participated`.
    case participated
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [GetThreadRootsInclude] { [.all, .participated] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .all: "all"
        case .participated: "participated"
        case .unknown(let value): value
        }
    }
}
