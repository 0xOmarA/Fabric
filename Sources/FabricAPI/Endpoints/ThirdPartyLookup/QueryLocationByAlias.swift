

/// Reverse-lookup third-party locations given a Matrix room alias.
///
/// `GET /_matrix/client/v3/thirdparty/location`
package struct QueryLocationByAlias: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = [ThirdPartyLocation]
    /// The operation.
    package static let operation = OperationID.queryLocationByAlias
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.fetch
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/thirdparty/location"

    /// The Matrix room alias to look up.
    package let alias: String

    /// Creates the request; a missing required parameter does not compile.
    package init(
        alias: String
    ) {
        self.alias = alias
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("thirdparty"), .literal("location")])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            QueryItem(name: "alias", value: alias)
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
