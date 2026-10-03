package import FabricJSON

/// Optional endpoint to generate a single-use, time-limited, m.login.token token.
///
/// `POST /_matrix/client/v1/login/get_token`
///
/// Added in Matrix v1.7.
package struct GenerateLoginToken: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GenerateLoginTokenResponse
    /// The operation.
    package static let operation = OperationID.generateLoginToken
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.nonIdempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.send
    /// The prefix family of the path.
    package static let base = APIBase.clientV1
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/login/get_token"

    /// The JSON request body.
    package let request: GenerateLoginTokenRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        request: GenerateLoginTokenRequest = GenerateLoginTokenRequest()
    ) {
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("login"), .literal("get_token")])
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

/// Additional authentication information for the user-interactive authentication API.
package struct GenerateLoginTokenRequestAuth: JSONCodable, Equatable {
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

/// A JSON object defined by the specification (GenerateLoginTokenRequest).
package struct GenerateLoginTokenRequest: JSONCodable, Equatable {
    /// Additional authentication information for the user-interactive authentication API.
    package let authValue: GenerateLoginTokenRequestAuth?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        authValue: GenerateLoginTokenRequestAuth? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.authValue = authValue
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        authValue = try json.decodeOptional(GenerateLoginTokenRequestAuth.self, at: "auth")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                authValue.map { JSONObject.Member(key: "auth", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["auth"]
}

/// A JSON object defined by the specification (GenerateLoginTokenResponse).
package struct GenerateLoginTokenResponse: JSONCodable, Equatable {
    /// The login token for the m.login.token login flow.
    package let loginToken: String

    /// The time remaining in milliseconds until the homeserver will no longer accept the token. 120000 (2
    /// minutes) is recommended as a default.
    package let expiresInMs: Int64

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        loginToken: String,
        expiresInMs: Int64,
        extensions: JSONObject = JSONObject()
    ) {
        self.loginToken = loginToken
        self.expiresInMs = expiresInMs
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        loginToken = try json.decode(String.self, at: "login_token")
        expiresInMs = try json.decode(Int64.self, at: "expires_in_ms")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "login_token", value: loginToken.jsonValue()),
                JSONObject.Member(key: "expires_in_ms", value: expiresInMs.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["login_token", "expires_in_ms"]
}
