package import FabricCore
package import FabricJSON

/// Set a profile field for a user.
///
/// `PUT /_matrix/client/v3/profile/{userId}/{keyName}`
package struct SetProfileField: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JSONObject
    /// The operation.
    package static let operation = OperationID.setProfileField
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
    package static let pathTemplate = "/profile/{userId}/{keyName}"

    /// The user whose profile field should be set.
    package let userId: UserId

    /// The name of the profile field to set. This MUST be either avatar_url, displayname, m.tz, or a custom
    /// field following the Common Namespaced Identifier Grammar.
    package let keyName: String

    /// The JSON request body, kept as the caller built it.
    package let content: JSONObject

    /// Creates the request; a missing required parameter does not compile.
    package init(
        userId: UserId,
        keyName: String,
        content: JSONObject
    ) {
        self.userId = userId
        self.keyName = keyName
        self.content = content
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
