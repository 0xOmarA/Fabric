package import FabricCore
package import FabricJSON

/// Authenticates the user.
///
/// `POST /_matrix/client/v3/login`
package struct Login: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = LoginResponse
    /// The operation.
    package static let operation = OperationID.login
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
    package static let pathTemplate = "/login"

    /// The JSON request body.
    package let request: LoginRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        request: LoginRequest
    ) {
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("login")])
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

/// A JSON object defined by the specification (LoginRequest).
package struct LoginRequest: JSONCodable, Equatable {
    /// The login type being used.
    package let type: String

    /// Identification information for a user
    package let identifier: UserIdentifier?

    /// The fully qualified user ID or just local part of the user ID, to log in. Deprecated in favour of
    /// identifier.
    package let user: String?

    /// When logging in using a third-party identifier, the medium of the identifier. Must be 'email'.
    /// Deprecated in favour of identifier.
    package let medium: String?

    /// Third-party identifier for the user. Deprecated in favour of identifier.
    package let address: String?

    /// Required when type is m.login.password. The user's password.
    package let password: Passphrase?

    /// Required when type is m.login.token. Part of Token-based login.
    package let token: String?

    /// ID of the client device. If this does not correspond to a known client device, a new device will be
    /// created. The given device ID must not be the same as a cross-signing key ID. The server will
    /// auto-generate a device_id if this is not specified.
    package let deviceId: DeviceId?

    /// A display name to assign to the newly-created device. Ignored if device_id corresponds to a known
    /// device.
    package let initialDeviceDisplayName: String?

    /// If true, the client supports refresh tokens.
    package let refreshToken: Bool?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        type: String,
        identifier: UserIdentifier? = nil,
        user: String? = nil,
        medium: String? = nil,
        address: String? = nil,
        password: Passphrase? = nil,
        token: String? = nil,
        deviceId: DeviceId? = nil,
        initialDeviceDisplayName: String? = nil,
        refreshToken: Bool? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.type = type
        self.identifier = identifier
        self.user = user
        self.medium = medium
        self.address = address
        self.password = password
        self.token = token
        self.deviceId = deviceId
        self.initialDeviceDisplayName = initialDeviceDisplayName
        self.refreshToken = refreshToken
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        type = try json.decode(String.self, at: "type")
        identifier = try json.decodeOptional(UserIdentifier.self, at: "identifier")
        user = try json.decodeOptional(String.self, at: "user")
        medium = try json.decodeOptional(String.self, at: "medium")
        address = try json.decodeOptional(String.self, at: "address")
        password = try json.decodeOptional(Passphrase.self, at: "password")
        token = try json.decodeOptional(String.self, at: "token")
        deviceId = try json.decodeOptional(DeviceId.self, at: "device_id")
        initialDeviceDisplayName = try json.decodeOptional(String.self, at: "initial_device_display_name")
        refreshToken = try json.decodeOptional(Bool.self, at: "refresh_token")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "type", value: type.jsonValue()),
                identifier.map { JSONObject.Member(key: "identifier", value: $0.jsonValue()) },
                user.map { JSONObject.Member(key: "user", value: $0.jsonValue()) },
                medium.map { JSONObject.Member(key: "medium", value: $0.jsonValue()) },
                address.map { JSONObject.Member(key: "address", value: $0.jsonValue()) },
                password.map { JSONObject.Member(key: "password", value: $0.jsonValue()) },
                token.map { JSONObject.Member(key: "token", value: $0.jsonValue()) },
                deviceId.map { JSONObject.Member(key: "device_id", value: $0.jsonValue()) },
                initialDeviceDisplayName.map { JSONObject.Member(key: "initial_device_display_name", value: $0.jsonValue()) },
                refreshToken.map { JSONObject.Member(key: "refresh_token", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["type", "identifier", "user", "medium", "address", "password", "token", "device_id", "initial_device_display_name", "refresh_token"]
}

/// Optional client configuration provided by the server. If present, clients SHOULD use the provided object
/// to reconfigure themselves, optionally validating the URLs within. This object takes the same form as the
/// one returned from .well-known autodiscovery.
package struct LoginResponseWellKnown: JSONCodable, Equatable {
    /// Used by clients to discover homeserver information.
    package let mHomeserver: WellKnownHomeserver

    /// Used by clients to discover identity server information.
    package let mIdentityServer: WellKnownIdentityServer?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        mHomeserver: WellKnownHomeserver,
        mIdentityServer: WellKnownIdentityServer? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.mHomeserver = mHomeserver
        self.mIdentityServer = mIdentityServer
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        mHomeserver = try json.decode(WellKnownHomeserver.self, at: "m.homeserver")
        mIdentityServer = try json.decodeOptional(WellKnownIdentityServer.self, at: "m.identity_server")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "m.homeserver", value: mHomeserver.jsonValue()),
                mIdentityServer.map { JSONObject.Member(key: "m.identity_server", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["m.homeserver", "m.identity_server"]
}

/// A JSON object defined by the specification (LoginResponse).
package struct LoginResponse: JSONCodable, Equatable {
    /// The fully-qualified Matrix ID for the account.
    package let userId: UserId

    /// An access token for the account. This access token can then be used to authorise other requests.
    package let accessToken: AccessToken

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

    /// ID of the logged-in device. Will be the same as the corresponding parameter in the request, if one was
    /// specified.
    package let deviceId: DeviceId

    /// Optional client configuration provided by the server. If present, clients SHOULD use the provided
    /// object to reconfigure themselves, optionally validating the URLs within. This object takes the same
    /// form as the one returned from .well-known autodiscovery.
    package let wellKnown: LoginResponseWellKnown?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        userId: UserId,
        accessToken: AccessToken,
        refreshToken: RefreshToken? = nil,
        expiresInMs: Int64? = nil,
        homeServer: ServerName? = nil,
        deviceId: DeviceId,
        wellKnown: LoginResponseWellKnown? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.userId = userId
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresInMs = expiresInMs
        self.homeServer = homeServer
        self.deviceId = deviceId
        self.wellKnown = wellKnown
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        userId = try json.decode(UserId.self, at: "user_id")
        accessToken = try json.decode(AccessToken.self, at: "access_token")
        refreshToken = try json.decodeOptional(RefreshToken.self, at: "refresh_token")
        expiresInMs = try json.decodeOptional(Int64.self, at: "expires_in_ms")
        homeServer = try json.decodeOptional(ServerName.self, at: "home_server")
        deviceId = try json.decode(DeviceId.self, at: "device_id")
        wellKnown = try json.decodeOptional(LoginResponseWellKnown.self, at: "well_known")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "user_id", value: userId.jsonValue()),
                JSONObject.Member(key: "access_token", value: accessToken.jsonValue()),
                refreshToken.map { JSONObject.Member(key: "refresh_token", value: $0.jsonValue()) },
                expiresInMs.map { JSONObject.Member(key: "expires_in_ms", value: $0.jsonValue()) },
                homeServer.map { JSONObject.Member(key: "home_server", value: $0.jsonValue()) },
                JSONObject.Member(key: "device_id", value: deviceId.jsonValue()),
                wellKnown.map { JSONObject.Member(key: "well_known", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["user_id", "access_token", "refresh_token", "expires_in_ms", "home_server", "device_id", "well_known"]
}
