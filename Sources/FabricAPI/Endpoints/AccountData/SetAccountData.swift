package import FabricCore
package import FabricJSON

/// Set some account data for the user.
///
/// `PUT /_matrix/client/v3/user/{userId}/account_data/{type}`
package struct SetAccountData: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JSONObject
    /// The operation.
    package static let operation = OperationID.setAccountData
    /// The HTTP method.
    package static let method = HTTPMethod.put
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.idempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.send
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/user/{userId}/account_data/{type}"

    /// The ID of the user to set account data for. The access token must be authorised to make requests for
    /// this user ID.
    package let userId: UserId

    /// The event type of the account data to set. Custom types should be namespaced to avoid clashes.
    package let type: String

    /// The JSON request body, kept as the caller built it.
    package let content: JSONObject

    /// Creates the request; a missing required parameter does not compile.
    package init(
        userId: UserId,
        type: String,
        content: JSONObject
    ) {
        self.userId = userId
        self.type = type
        self.content = content
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("user"),
                .parameter(userId.rawValue),
                .literal("account_data"),
                .parameter(type),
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
