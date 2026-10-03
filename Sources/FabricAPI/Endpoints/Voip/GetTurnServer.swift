package import FabricCore
package import FabricJSON

/// Obtain TURN server credentials.
///
/// `GET /_matrix/client/v3/voip/turnServer`
package struct GetTurnServer: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetTurnServerResponse
    /// The operation.
    package static let operation = OperationID.getTurnServer
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.fetch
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/voip/turnServer"

    /// Creates the request; a missing required parameter does not compile.
    package init() {}

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("voip"), .literal("turnServer")])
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

/// A JSON object defined by the specification (GetTurnServerResponse).
package struct GetTurnServerResponse: JSONCodable, Equatable {
    /// The username to use.
    package let username: String

    /// The password to use.
    package let password: Passphrase

    /// A list of TURN URIs
    package let uris: [String]

    /// The time-to-live in seconds
    package let ttl: Int64

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        username: String,
        password: Passphrase,
        uris: [String],
        ttl: Int64,
        extensions: JSONObject = JSONObject()
    ) {
        self.username = username
        self.password = password
        self.uris = uris
        self.ttl = ttl
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        username = try json.decode(String.self, at: "username")
        password = try json.decode(Passphrase.self, at: "password")
        uris = try json.decode([String].self, at: "uris")
        ttl = try json.decode(Int64.self, at: "ttl")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "username", value: username.jsonValue()),
                JSONObject.Member(key: "password", value: password.jsonValue()),
                JSONObject.Member(key: "uris", value: uris.jsonValue()),
                JSONObject.Member(key: "ttl", value: ttl.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["username", "password", "uris", "ttl"]
}
