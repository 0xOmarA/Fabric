

/// Begins the validation process for a phone number for association with the user's account.
///
/// `POST /_matrix/client/v3/account/3pid/msisdn/requestToken`
package struct RequestTokenTo3PIDMSISDN: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = RequestTokenResponse
    /// The operation.
    package static let operation = OperationID.requestTokenTo3PIDMSISDN
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// How the operation authenticates.
    package static let auth = AuthRequirement.none
    /// What repeating the request does on the server.
    package static let effect = EffectClass.nonIdempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.send
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/account/3pid/msisdn/requestToken"

    /// The JSON request body.
    package let request: RequestMsisdnValidation

    /// Creates the request; a missing required parameter does not compile.
    package init(
        request: RequestMsisdnValidation
    ) {
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("account"),
                .literal("3pid"),
                .literal("msisdn"),
                .literal("requestToken"),
            ])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        []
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
