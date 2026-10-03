package import FabricCore
package import FabricJSON

/// Lists a server's published room directory with an optional filter
///
/// `POST /_matrix/client/v3/publicRooms`
package struct QueryPublicRooms: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = PublicRoomsResponse
    /// The operation.
    package static let operation = OperationID.queryPublicRooms
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.send
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/publicRooms"

    /// The server to fetch the published room directory from. Defaults to the local server. Case sensitive.
    package let server: ServerName?

    /// The JSON request body.
    package let request: QueryPublicRoomsRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        server: ServerName? = nil,
        request: QueryPublicRoomsRequest = QueryPublicRoomsRequest()
    ) {
        self.server = server
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("publicRooms")])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            server.map { QueryItem(name: "server", value: $0.rawValue) }
        ] as [QueryItem?]).compactMap(\.self)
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

/// Filter to apply to the results.
package struct QueryPublicRoomsRequestFilter: JSONCodable, Equatable {
    /// An optional string to search for in the room metadata, e.g. name, topic, canonical alias, etc.
    package let genericSearchTerm: String?

    /// An optional list of room types to search for. To include rooms without a room type, specify null
    /// within this list. When not specified, all applicable rooms (regardless of type) are returned.
    package let roomTypes: [JSONValue]?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        genericSearchTerm: String? = nil,
        roomTypes: [JSONValue]? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.genericSearchTerm = genericSearchTerm
        self.roomTypes = roomTypes
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        genericSearchTerm = try json.decodeOptional(String.self, at: "generic_search_term")
        roomTypes = try json.decodeOptional([JSONValue].self, at: "room_types")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                genericSearchTerm.map { JSONObject.Member(key: "generic_search_term", value: $0.jsonValue()) },
                roomTypes.map { JSONObject.Member(key: "room_types", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["generic_search_term", "room_types"]
}

/// A JSON object defined by the specification (QueryPublicRoomsRequest).
package struct QueryPublicRoomsRequest: JSONCodable, Equatable {
    /// Limit the number of results returned.
    package let limit: Int64?

    /// A pagination token from a previous request, allowing clients to get the next (or previous) batch of
    /// rooms. The direction of pagination is specified solely by which token is supplied, rather than via an
    /// explicit flag.
    package let since: String?

    /// Filter to apply to the results.
    package let filter: QueryPublicRoomsRequestFilter?

    /// Whether or not to include all known networks/protocols from application services on the homeserver.
    /// Defaults to false.
    package let includeAllNetworks: Bool?

    /// The specific third-party network/protocol to request from the homeserver. Can only be used if
    /// include_all_networks is false.
    package let thirdPartyInstanceId: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        limit: Int64? = nil,
        since: String? = nil,
        filter: QueryPublicRoomsRequestFilter? = nil,
        includeAllNetworks: Bool? = nil,
        thirdPartyInstanceId: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.limit = limit
        self.since = since
        self.filter = filter
        self.includeAllNetworks = includeAllNetworks
        self.thirdPartyInstanceId = thirdPartyInstanceId
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        limit = try json.decodeOptional(Int64.self, at: "limit")
        since = try json.decodeOptional(String.self, at: "since")
        filter = try json.decodeOptional(QueryPublicRoomsRequestFilter.self, at: "filter")
        includeAllNetworks = try json.decodeOptional(Bool.self, at: "include_all_networks")
        thirdPartyInstanceId = try json.decodeOptional(String.self, at: "third_party_instance_id")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                limit.map { JSONObject.Member(key: "limit", value: $0.jsonValue()) },
                since.map { JSONObject.Member(key: "since", value: $0.jsonValue()) },
                filter.map { JSONObject.Member(key: "filter", value: $0.jsonValue()) },
                includeAllNetworks.map { JSONObject.Member(key: "include_all_networks", value: $0.jsonValue()) },
                thirdPartyInstanceId.map { JSONObject.Member(key: "third_party_instance_id", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["limit", "since", "filter", "include_all_networks", "third_party_instance_id"]
}
