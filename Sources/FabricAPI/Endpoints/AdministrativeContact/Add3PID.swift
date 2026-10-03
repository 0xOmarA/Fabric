package import FabricJSON

/// Adds contact information to the user's account.
///
/// `POST /_matrix/client/v3/account/3pid/add`
package struct Add3PID: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JSONObject
    /// The operation.
    package static let operation = OperationID.add3PID
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.idempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.send
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/account/3pid/add"

    /// The JSON request body.
    package let request: Add3PIDRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        request: Add3PIDRequest
    ) {
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("account"), .literal("3pid"), .literal("add")])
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
package struct Add3PIDRequestAuth: JSONCodable, Equatable {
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

/// A JSON object defined by the specification (Add3PIDRequest).
package struct Add3PIDRequest: JSONCodable, Equatable {
    /// Additional authentication information for the user-interactive authentication API.
    package let authValue: Add3PIDRequestAuth?

    /// The client secret used in the session with the homeserver.
    package let clientSecret: String

    /// The session identifier given by the homeserver.
    package let sid: String

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        authValue: Add3PIDRequestAuth? = nil,
        clientSecret: String,
        sid: String,
        extensions: JSONObject = JSONObject()
    ) {
        self.authValue = authValue
        self.clientSecret = clientSecret
        self.sid = sid
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        authValue = try json.decodeOptional(Add3PIDRequestAuth.self, at: "auth")
        clientSecret = try json.decode(String.self, at: "client_secret")
        sid = try json.decode(String.self, at: "sid")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                authValue.map { JSONObject.Member(key: "auth", value: $0.jsonValue()) },
                JSONObject.Member(key: "client_secret", value: clientSecret.jsonValue()),
                JSONObject.Member(key: "sid", value: sid.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["auth", "client_secret", "sid"]
}
