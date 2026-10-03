

/// Get the OAuth 2.0 authorisation server metadata.
///
/// `GET /_matrix/client/v1/auth_metadata`
package struct GetAuthMetadata: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = AuthServerMetadata
    /// The operation.
    package static let operation = OperationID.getAuthMetadata
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.none
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.authentication
    /// The prefix family of the path.
    package static let base = APIBase.clientV1
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/auth_metadata"

    /// Creates the request; a missing required parameter does not compile.
    package init() {}

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("auth_metadata")])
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
        .discovery
    }

    /// Decodes the success response.
    package static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> Response {
        try ResponseDecoding.decode(Response.self, from: response)
    }
}
