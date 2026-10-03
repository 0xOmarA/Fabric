package import FabricCore
package import FabricJSON

/// Gets information about the locked status of a particular user.
///
/// `GET /_matrix/client/v1/admin/lock/{userId}`
///
/// Added in Matrix v1.18.
package struct GetAdminLockUser: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetAdminLockUserResponse
    /// The operation.
    package static let operation = OperationID.getAdminLockUser
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.fetch
    /// The prefix family of the path.
    package static let base = APIBase.clientV1
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/admin/lock/{userId}"

    /// The user to look up.
    package let userId: UserId

    /// Creates the request; a missing required parameter does not compile.
    package init(
        userId: UserId
    ) {
        self.userId = userId
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("admin"),
                .literal("lock"),
                .parameter(userId.rawValue),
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

/// A JSON object defined by the specification (GetAdminLockUserResponse).
package struct GetAdminLockUserResponse: JSONCodable, Equatable {
    /// Whether the target account is locked.
    package let locked: Bool

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        locked: Bool,
        extensions: JSONObject = JSONObject()
    ) {
        self.locked = locked
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        locked = try json.decode(Bool.self, at: "locked")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "locked", value: locked.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["locked"]
}
