package import FabricCore
package import FabricJSON

/// Get a profile field for a user.
///
/// `GET /_matrix/client/v3/profile/{userId}/{keyName}`
package struct GetProfileField: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JSONObject
    /// The operation.
    package static let operation = OperationID.getProfileField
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
    package static let pathTemplate = "/profile/{userId}/{keyName}"

    /// The user whose profile field should be returned.
    package let userId: UserId

    /// The name of the profile field to retrieve.
    package let keyName: String

    /// Creates the request; a missing required parameter does not compile.
    package init(
        userId: UserId,
        keyName: String
    ) {
        self.userId = userId
        self.keyName = keyName
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("profile"),
                .parameter(userId.rawValue),
                .parameter(keyName),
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
