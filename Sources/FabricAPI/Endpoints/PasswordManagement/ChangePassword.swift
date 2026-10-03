package import FabricCore
package import FabricJSON

/// Changes a user's password.
///
/// `POST /_matrix/client/v3/account/password`
package struct ChangePassword: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JSONObject
    /// The operation.
    package static let operation = OperationID.changePassword
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// How the operation authenticates.
    package static let auth = AuthRequirement.optionalToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.idempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.authentication
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/account/password"

    /// The JSON request body.
    package let request: ChangePasswordRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        request: ChangePasswordRequest
    ) {
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("account"), .literal("password")])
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

/// The JSON request body of changePassword.
package struct ChangePasswordRequest: JSONCodable, Equatable {
    /// The new password for the account.
    package let newPassword: Passphrase

    /// Whether the user's other access tokens, and their associated devices, should be revoked if the request
    /// succeeds. Defaults to true.
    package let logoutDevices: Bool?

    /// Additional authentication information for the user-interactive authentication API.
    package let authValue: UIAAuthData?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        newPassword: Passphrase,
        logoutDevices: Bool? = nil,
        authValue: UIAAuthData? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.newPassword = newPassword
        self.logoutDevices = logoutDevices
        self.authValue = authValue
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        newPassword = try json.decode(Passphrase.self, at: "new_password")
        logoutDevices = try json.decodeOptional(Bool.self, at: "logout_devices")
        authValue = try json.decodeOptional(UIAAuthData.self, at: "auth")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "new_password", value: newPassword.jsonValue()),
                logoutDevices.map { JSONObject.Member(key: "logout_devices", value: $0.jsonValue()) },
                authValue.map { JSONObject.Member(key: "auth", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["new_password", "logout_devices", "auth"]
}
