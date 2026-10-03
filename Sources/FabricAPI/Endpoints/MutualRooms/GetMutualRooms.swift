package import FabricCore
package import FabricJSON

/// Get the list of rooms that the user shares with another user.
///
/// `GET /_matrix/client/v1/mutual_rooms`
package struct GetMutualRooms: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetMutualRoomsResponse
    /// The operation.
    package static let operation = OperationID.getMutualRooms
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.fetch
    /// The prefix family of the path.
    package static let base = APIBase.clientV1
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/mutual_rooms"

    /// The MXID of the user to check for mutual rooms with.
    package let userId: UserId

    /// A pagination token from a previous result. This should be a next_batch result from a previous call to
    /// this endpoint. If not provided, the server will return the first batch of results.
    package let from: String?

    /// Creates the request; a missing required parameter does not compile.
    package init(
        userId: UserId,
        from: String? = nil
    ) {
        self.userId = userId
        self.from = from
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("mutual_rooms")])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            QueryItem(name: "user_id", value: userId.rawValue),
            from.map { QueryItem(name: "from", value: $0) }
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

/// A JSON object defined by the specification (GetMutualRoomsResponse).
package struct GetMutualRoomsResponse: JSONCodable, Equatable {
    /// A list of room IDs where both the authenticated user and user_id have a membership of type join.
    package let joined: [RoomId]

    /// The number of such rooms. This is the total count even if the response is batched and joined doesn't
    /// include all rooms. This MAY be inaccurate if the server is unable to calculate the exact number of
    /// rooms.
    package let count: Int64

    /// A pagination token to retrieve the next batch of results. This will be absent if there are no more
    /// results to return.
    package let nextBatch: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        joined: [RoomId],
        count: Int64,
        nextBatch: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.joined = joined
        self.count = count
        self.nextBatch = nextBatch
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        joined = try json.decode([RoomId].self, at: "joined")
        count = try json.decode(Int64.self, at: "count")
        nextBatch = try json.decodeOptional(String.self, at: "next_batch")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "joined", value: joined.jsonValue()),
                JSONObject.Member(key: "count", value: count.jsonValue()),
                nextBatch.map { JSONObject.Member(key: "next_batch", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["joined", "count", "next_batch"]
}
