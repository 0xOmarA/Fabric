package import FabricJSON
package import FabricProtocol

/// Upload cross-signing keys.
///
/// `POST /_matrix/client/v3/keys/device_signing/upload`
///
/// Added in Matrix v1.1.
package struct UploadCrossSigningKeys: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JSONObject
    /// The operation.
    package static let operation = OperationID.uploadCrossSigningKeys
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.idempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.keys
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/keys/device_signing/upload"

    /// The JSON request body.
    package let request: UploadCrossSigningKeysRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        request: UploadCrossSigningKeysRequest = UploadCrossSigningKeysRequest()
    ) {
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("keys"),
                .literal("device_signing"),
                .literal("upload"),
            ])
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

/// The JSON request body of uploadCrossSigningKeys.
package struct UploadCrossSigningKeysRequest: JSONCodable, Equatable {
    /// Optional. The user's master signing key.
    package let masterKey: CrossSigningKeyObject?

    /// Optional. The user's self-signing key. Must be signed by the accompanying master signing key, or by
    /// the user's most recently uploaded master signing key if no master signing key is included in the
    /// request.
    package let selfSigningKey: CrossSigningKeyObject?

    /// Optional. The user's user-signing key. Must be signed by the accompanying master signing key, or by
    /// the user's most recently uploaded master signing key if no master signing key is included in the
    /// request.
    package let userSigningKey: CrossSigningKeyObject?

    /// Additional authentication information for the user-interactive authentication API.
    package let authValue: UIAAuthData?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        masterKey: CrossSigningKeyObject? = nil,
        selfSigningKey: CrossSigningKeyObject? = nil,
        userSigningKey: CrossSigningKeyObject? = nil,
        authValue: UIAAuthData? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.masterKey = masterKey
        self.selfSigningKey = selfSigningKey
        self.userSigningKey = userSigningKey
        self.authValue = authValue
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        masterKey = try json.decodeOptional(CrossSigningKeyObject.self, at: "master_key")
        selfSigningKey = try json.decodeOptional(CrossSigningKeyObject.self, at: "self_signing_key")
        userSigningKey = try json.decodeOptional(CrossSigningKeyObject.self, at: "user_signing_key")
        authValue = try json.decodeOptional(UIAAuthData.self, at: "auth")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                masterKey.map { JSONObject.Member(key: "master_key", value: $0.jsonValue()) },
                selfSigningKey.map { JSONObject.Member(key: "self_signing_key", value: $0.jsonValue()) },
                userSigningKey.map { JSONObject.Member(key: "user_signing_key", value: $0.jsonValue()) },
                authValue.map { JSONObject.Member(key: "auth", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["master_key", "self_signing_key", "user_signing_key", "auth"]
}
