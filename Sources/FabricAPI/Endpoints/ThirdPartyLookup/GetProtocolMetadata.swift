

/// Retrieve metadata about a specific protocol that the homeserver supports.
///
/// `GET /_matrix/client/v3/thirdparty/protocol/{protocol}`
package struct GetProtocolMetadata: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = ThirdPartyProtocol
    /// The operation.
    package static let operation = OperationID.getProtocolMetadata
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
    package static let pathTemplate = "/thirdparty/protocol/{protocol}"

    /// The name of the protocol.
    package let `protocol`: String

    /// Creates the request; a missing required parameter does not compile.
    package init(
        `protocol`: String
    ) {
        self.`protocol` = `protocol`
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("thirdparty"),
                .literal("protocol"),
                .parameter(`protocol`),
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
