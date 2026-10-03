package import FabricCore
package import FabricJSON

/// Get an OpenID token object to verify the requester's identity.
///
/// `POST /_matrix/client/v3/user/{userId}/openid/request_token`
package struct RequestOpenIdToken: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = OpenIdTokenResponse
    /// The operation.
    package static let operation = OperationID.requestOpenIdToken
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.nonIdempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.send
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/user/{userId}/openid/request_token"

    /// The user to request an OpenID token for. Should be the user who is authenticated for the request.
    package let userId: UserId

    /// The JSON request body, kept as the caller built it.
    package let content: JSONObject

    /// Creates the request; a missing required parameter does not compile.
    package init(
        userId: UserId,
        content: JSONObject
    ) {
        self.userId = userId
        self.content = content
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("user"),
                .parameter(userId.rawValue),
                .literal("openid"),
                .literal("request_token"),
            ])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        []
    }

    /// The request body.
    package var body: RequestBody {
        .json(EncodedJSON(content.jsonValue()))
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
