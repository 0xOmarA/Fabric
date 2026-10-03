package import FabricJSON

/// Gets information about a Policy Server's configuration, if available.
///
/// `GET /.well-known/matrix/policy_server`
///
/// Added in Matrix v1.18.
package struct GetWellknownPolicy: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetWellknownPolicyResponse
    /// The operation.
    package static let operation = OperationID.getWellknownPolicy
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.none
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.fetch
    /// The prefix family of the path.
    package static let base = APIBase.wellKnown
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/policy_server"

    /// Creates the request; a missing required parameter does not compile.
    package init() {}

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("policy_server")])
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

/// The unpadded base64-encoded public keys for the Policy Server. MUST contain at least ed25519.
package struct GetWellknownPolicyResponsePublicKeys: JSONCodable, Equatable {
    /// The unpadded base64-encoded ed25519 public key for the Policy Server.
    package let ed25519: String

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        ed25519: String,
        extensions: JSONObject = JSONObject()
    ) {
        self.ed25519 = ed25519
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        ed25519 = try json.decode(String.self, at: "ed25519")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "ed25519", value: ed25519.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["ed25519"]
}

/// A JSON object defined by the specification (GetWellknownPolicyResponse).
package struct GetWellknownPolicyResponse: JSONCodable, Equatable {
    /// The unpadded base64-encoded public keys for the Policy Server. MUST contain at least ed25519.
    package let publicKeys: GetWellknownPolicyResponsePublicKeys

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        publicKeys: GetWellknownPolicyResponsePublicKeys,
        extensions: JSONObject = JSONObject()
    ) {
        self.publicKeys = publicKeys
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        publicKeys = try json.decode(GetWellknownPolicyResponsePublicKeys.self, at: "public_keys")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "public_keys", value: publicKeys.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["public_keys"]
}
