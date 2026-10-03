package import FabricCore

/// Lists a server's published room directory
///
/// `GET /_matrix/client/v3/publicRooms`
package struct GetPublicRooms: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = PublicRoomsResponse
    /// The operation.
    package static let operation = OperationID.getPublicRooms
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.optionalToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.fetch
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/publicRooms"

    /// Limit the number of results returned.
    package let limit: Int64?

    /// A pagination token from a previous request, allowing clients to get the next (or previous) batch of
    /// rooms. The direction of pagination is specified solely by which token is supplied, rather than via an
    /// explicit flag.
    package let since: String?

    /// The server to fetch the published room directory from. Defaults to the local server. Case sensitive.
    package let server: ServerName?

    /// Creates the request; a missing required parameter does not compile.
    package init(
        limit: Int64? = nil,
        since: String? = nil,
        server: ServerName? = nil
    ) {
        self.limit = limit
        self.since = since
        self.server = server
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("publicRooms")])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            limit.map { QueryItem(name: "limit", value: String($0)) },
            since.map { QueryItem(name: "since", value: $0) },
            server.map { QueryItem(name: "server", value: $0.rawValue) }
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
