package import FabricJSON

/// Adds contact information to the user's account.
///
/// `POST /_matrix/client/v3/account/3pid`
///
/// Deprecated by the specification.
package struct Post3PIDs: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = Post3PIDsResponse
    /// The operation.
    package static let operation = OperationID.post3PIDs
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
    package static let pathTemplate = "/account/3pid"

    /// The JSON request body.
    package let request: Post3PIDsRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        request: Post3PIDsRequest
    ) {
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("account"), .literal("3pid")])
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

/// The third-party credentials to associate with the account.
package struct Post3PIDsRequestThreePidCreds: JSONCodable, Equatable {
    /// The client secret used in the session with the identity server.
    package let clientSecret: String

    /// The identity server to use.
    package let idServer: String

    /// An access token previously registered with the identity server. Servers can treat this as optional to
    /// distinguish between r0.5-compatible clients and this specification version.
    package let idAccessToken: String

    /// The session identifier given by the identity server.
    package let sid: String

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        clientSecret: String,
        idServer: String,
        idAccessToken: String,
        sid: String,
        extensions: JSONObject = JSONObject()
    ) {
        self.clientSecret = clientSecret
        self.idServer = idServer
        self.idAccessToken = idAccessToken
        self.sid = sid
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        clientSecret = try json.decode(String.self, at: "client_secret")
        idServer = try json.decode(String.self, at: "id_server")
        idAccessToken = try json.decode(String.self, at: "id_access_token")
        sid = try json.decode(String.self, at: "sid")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "client_secret", value: clientSecret.jsonValue()),
                JSONObject.Member(key: "id_server", value: idServer.jsonValue()),
                JSONObject.Member(key: "id_access_token", value: idAccessToken.jsonValue()),
                JSONObject.Member(key: "sid", value: sid.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["client_secret", "id_server", "id_access_token", "sid"]
}

/// A JSON object defined by the specification (Post3PIDsRequest).
package struct Post3PIDsRequest: JSONCodable, Equatable {
    /// The third-party credentials to associate with the account.
    package let threePidCreds: Post3PIDsRequestThreePidCreds

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        threePidCreds: Post3PIDsRequestThreePidCreds,
        extensions: JSONObject = JSONObject()
    ) {
        self.threePidCreds = threePidCreds
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        threePidCreds = try json.decode(Post3PIDsRequestThreePidCreds.self, at: "three_pid_creds")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "three_pid_creds", value: threePidCreds.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["three_pid_creds"]
}

/// A JSON object defined by the specification (Post3PIDsResponse).
package struct Post3PIDsResponse: JSONCodable, Equatable {
    /// An optional field containing a URL where the client must submit the validation token to, with
    /// identical parameters to the Identity Service API's POST /validate/email/submitToken endpoint (without
    /// the requirement for an access token). The homeserver must send this token to the user (if applicable),
    /// who should then be prompted to provide it to the client.
    package let submitUrl: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        submitUrl: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.submitUrl = submitUrl
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        submitUrl = try json.decodeOptional(String.self, at: "submit_url")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                submitUrl.map { JSONObject.Member(key: "submit_url", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["submit_url"]
}
