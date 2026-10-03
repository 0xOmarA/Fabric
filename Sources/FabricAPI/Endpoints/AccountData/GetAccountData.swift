package import FabricCore
package import FabricJSON

/// Get some account data for the user.
///
/// `GET /_matrix/client/v3/user/{userId}/account_data/{type}`
package struct GetAccountData: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JSONObject
    /// The operation.
    package static let operation = OperationID.getAccountData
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
    package static let pathTemplate = "/user/{userId}/account_data/{type}"

    /// The ID of the user to get account data for. The access token must be authorised to make requests for
    /// this user ID.
    package let userId: UserId

    /// The event type of the account data to get. Custom types should be namespaced to avoid clashes.
    package let type: String

    /// Creates the request; a missing required parameter does not compile.
    package init(
        userId: UserId,
        type: String
    ) {
        self.userId = userId
        self.type = type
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
