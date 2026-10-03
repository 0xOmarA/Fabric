package import FabricCore
package import FabricJSON
package import FabricProtocol

/// Register for an account on this homeserver.
///
/// `POST /_matrix/client/v3/register`
package struct Register: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = RegisterResponse
    /// The operation.
    package static let operation = OperationID.register
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// How the operation authenticates.
    package static let auth = AuthRequirement.none
    /// What repeating the request does on the server.
    package static let effect = EffectClass.nonIdempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.authentication
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/register"

    /// The kind of account to register. Defaults to user.
    package let kind: RegisterKind?

    /// The JSON request body.
    package let request: RegisterRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        kind: RegisterKind? = nil,
        request: RegisterRequest = RegisterRequest()
    ) {
        self.kind = kind
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("register")])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            kind.map { QueryItem(name: "kind", value: $0.wireValue) }
        ] as [QueryItem?]).compactMap(\.self)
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

/// Additional authentication information for the user-interactive authentication API. Note that this
/// information is *not* used to define how the registered user should be authenticated, but is instead used
/// to authenticate the register call itself.
package struct RegisterRequestAuth: JSONCodable, Equatable {
    /// The authentication type that the client is attempting to complete. May be omitted if session is given,
    /// and the client is reissuing a request which it believes has been completed out-of-band (for example,
    /// via the fallback mechanism).
    package let type: String?

    /// The value of the session key given by the homeserver.
    package let session: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        type: String? = nil,
        session: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.type = type
        self.session = session
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        type = try json.decodeOptional(String.self, at: "type")
        session = try json.decodeOptional(String.self, at: "session")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                type.map { JSONObject.Member(key: "type", value: $0.jsonValue()) },
                session.map { JSONObject.Member(key: "session", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["type", "session"]
}

/// A JSON object defined by the specification (RegisterRequest).
package struct RegisterRequest: JSONCodable, Equatable {
    /// Additional authentication information for the user-interactive authentication API. Note that this
    /// information is *not* used to define how the registered user should be authenticated, but is instead
    /// used to authenticate the register call itself.
    package let authValue: RegisterRequestAuth?

    /// The basis for the localpart of the desired Matrix ID. If omitted, the homeserver MUST generate a
    /// Matrix ID local part.
    package let username: String?

    /// The desired password for the account.
    package let password: Passphrase?

    /// ID of the client device. If this does not correspond to a known client device, a new device will be
    /// created. The server will auto-generate a device_id if this is not specified.
    package let deviceId: DeviceId?

    /// A display name to assign to the newly-created device. Ignored if device_id corresponds to a known
    /// device.
    package let initialDeviceDisplayName: String?

    /// If true, an access_token and device_id should not be returned from this call, therefore preventing an
    /// automatic login. Defaults to false.
    package let inhibitLogin: Bool?

    /// If true, the client supports refresh tokens.
    package let refreshToken: Bool?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        authValue: RegisterRequestAuth? = nil,
        username: String? = nil,
        password: Passphrase? = nil,
        deviceId: DeviceId? = nil,
        initialDeviceDisplayName: String? = nil,
        inhibitLogin: Bool? = nil,
        refreshToken: Bool? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.authValue = authValue
        self.username = username
        self.password = password
        self.deviceId = deviceId
        self.initialDeviceDisplayName = initialDeviceDisplayName
        self.inhibitLogin = inhibitLogin
        self.refreshToken = refreshToken
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        authValue = try json.decodeOptional(RegisterRequestAuth.self, at: "auth")
        username = try json.decodeOptional(String.self, at: "username")
        password = try json.decodeOptional(Passphrase.self, at: "password")
        deviceId = try json.decodeOptional(DeviceId.self, at: "device_id")
        initialDeviceDisplayName = try json.decodeOptional(String.self, at: "initial_device_display_name")
        inhibitLogin = try json.decodeOptional(Bool.self, at: "inhibit_login")
        refreshToken = try json.decodeOptional(Bool.self, at: "refresh_token")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                authValue.map { JSONObject.Member(key: "auth", value: $0.jsonValue()) },
                username.map { JSONObject.Member(key: "username", value: $0.jsonValue()) },
                password.map { JSONObject.Member(key: "password", value: $0.jsonValue()) },
                deviceId.map { JSONObject.Member(key: "device_id", value: $0.jsonValue()) },
                initialDeviceDisplayName.map { JSONObject.Member(key: "initial_device_display_name", value: $0.jsonValue()) },
                inhibitLogin.map { JSONObject.Member(key: "inhibit_login", value: $0.jsonValue()) },
                refreshToken.map { JSONObject.Member(key: "refresh_token", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["auth", "username", "password", "device_id", "initial_device_display_name", "inhibit_login", "refresh_token"]
}

/// A JSON object defined by the specification (RegisterResponse).
package struct RegisterResponse: JSONCodable, Equatable {
    /// The fully-qualified Matrix user ID (MXID) that has been registered.
    package let userId: UserId

    /// An access token for the account. This access token can then be used to authorise other requests.
    /// Required if the inhibit_login option is false.
    package let accessToken: AccessToken?

    /// A refresh token for the account. This token can be used to obtain a new access token when it expires
    /// by calling the /refresh endpoint.
    package let refreshToken: RefreshToken?

    /// The lifetime of the access token, in milliseconds. Once the access token has expired a new access
    /// token can be obtained by using the provided refresh token. If no refresh token is provided, the client
    /// will need to re-log in to obtain a new access token. If not given, the client can assume that the
    /// access token will not expire.
    package let expiresInMs: Int64?

    /// The server_name of the homeserver on which the account has been registered.
    package let homeServer: ServerName?

    /// ID of the registered device. Will be the same as the corresponding parameter in the request, if one
    /// was specified. Required if the inhibit_login option is false.
    package let deviceId: DeviceId?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        userId: UserId,
        accessToken: AccessToken? = nil,
        refreshToken: RefreshToken? = nil,
        expiresInMs: Int64? = nil,
        homeServer: ServerName? = nil,
        deviceId: DeviceId? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.userId = userId
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresInMs = expiresInMs
        self.homeServer = homeServer
        self.deviceId = deviceId
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        userId = try json.decode(UserId.self, at: "user_id")
        accessToken = try json.decodeOptional(AccessToken.self, at: "access_token")
        refreshToken = try json.decodeOptional(RefreshToken.self, at: "refresh_token")
        expiresInMs = try json.decodeOptional(Int64.self, at: "expires_in_ms")
        homeServer = try json.decodeOptional(ServerName.self, at: "home_server")
        deviceId = try json.decodeOptional(DeviceId.self, at: "device_id")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "user_id", value: userId.jsonValue()),
                accessToken.map { JSONObject.Member(key: "access_token", value: $0.jsonValue()) },
                refreshToken.map { JSONObject.Member(key: "refresh_token", value: $0.jsonValue()) },
                expiresInMs.map { JSONObject.Member(key: "expires_in_ms", value: $0.jsonValue()) },
                homeServer.map { JSONObject.Member(key: "home_server", value: $0.jsonValue()) },
                deviceId.map { JSONObject.Member(key: "device_id", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["user_id", "access_token", "refresh_token", "expires_in_ms", "home_server", "device_id"]
}

/// The values of the RegisterKind field; other values are kept verbatim.
package enum RegisterKind: OpenStringEnum {
    /// `guest`.
    case guest
    /// `user`.
    case user
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [RegisterKind] { [.guest, .user] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .guest: "guest"
        case .user: "user"
        case .unknown(let value): value
        }
    }
}
