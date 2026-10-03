package import FabricJSON

/// Retrieve Matrix-side portals rooms leading to a third-party location.
///
/// `GET /_matrix/client/v3/thirdparty/location/{protocol}`
package struct QueryLocationByProtocol: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = [ThirdPartyLocation]
    /// The operation.
    package static let operation = OperationID.queryLocationByProtocol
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
    package static let pathTemplate = "/thirdparty/location/{protocol}"

    /// The protocol used to communicate to the third-party network.
    package let `protocol`: String

    /// One or more custom fields to help identify the third-party location.
    package let fields: JSONMap<String>?

    /// Creates the request; a missing required parameter does not compile.
    package init(
        `protocol`: String,
        fields: JSONMap<String>? = nil
    ) {
        self.`protocol` = `protocol`
        self.fields = fields
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("thirdparty"),
                .literal("location"),
                .parameter(`protocol`),
            ])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        [QueryItem]() +
            (fields?.entries ?? [:]).sorted { $0.key < $1.key }.map { QueryItem(name: $0.key.rawValue, value: $0.value) }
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
