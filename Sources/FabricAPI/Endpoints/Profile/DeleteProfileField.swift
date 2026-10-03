package import FabricCore
package import FabricJSON

/// Remove a profile field from a user.
///
/// `DELETE /_matrix/client/v3/profile/{userId}/{keyName}`
///
/// Added in Matrix v1.16.
package struct DeleteProfileField: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JSONObject
    /// The operation.
    package static let operation = OperationID.deleteProfileField
    /// The HTTP method.
    package static let method = HTTPMethod.delete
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

    /// The user whose profile field should be deleted.
    package let userId: UserId

    /// The name of the profile field to delete.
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
