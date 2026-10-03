package import FabricCore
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

/// Optional. The user's master signing key.
package struct UploadCrossSigningKeysRequestMasterKey: JSONCodable, Equatable {
    /// The ID of the user the key belongs to.
    package let userId: UserId

    /// What the key is used for.
    package let usage: [UploadCrossSigningKeysRequestMasterKeyUsage]

    /// The public key. The object must have exactly one property, whose name is in the form
    /// <algorithm>:<unpadded_base64_public_key>, and whose value is the unpadded base64 public key.
    package let keys: JSONMap<String>

    /// Signatures of the key, calculated using the process described at Signing JSON. Optional for the master
    /// signing key. Other keys must be signed by the user's master signing key.
    package let signatures: JSONObject?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        userId: UserId,
        usage: [UploadCrossSigningKeysRequestMasterKeyUsage],
        keys: JSONMap<String>,
        signatures: JSONObject? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.userId = userId
        self.usage = usage
        self.keys = keys
        self.signatures = signatures
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        userId = try json.decode(UserId.self, at: "user_id")
        usage = try json.decode([UploadCrossSigningKeysRequestMasterKeyUsage].self, at: "usage")
        keys = try json.decode(JSONMap<String>.self, at: "keys")
        signatures = try json.decodeOptional(JSONObject.self, at: "signatures")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "user_id", value: userId.jsonValue()),
                JSONObject.Member(key: "usage", value: usage.jsonValue()),
                JSONObject.Member(key: "keys", value: keys.jsonValue()),
                signatures.map { JSONObject.Member(key: "signatures", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["user_id", "usage", "keys", "signatures"]
}

/// Optional. The user's self-signing key. Must be signed by the accompanying master signing key, or by the
/// user's most recently uploaded master signing key if no master signing key is included in the request.
package struct UploadCrossSigningKeysRequestSelfSigningKey: JSONCodable, Equatable {
    /// The ID of the user the key belongs to.
    package let userId: UserId

    /// What the key is used for.
    package let usage: [UploadCrossSigningKeysRequestSelfSigningKeyUsage]

    /// The public key. The object must have exactly one property, whose name is in the form
    /// <algorithm>:<unpadded_base64_public_key>, and whose value is the unpadded base64 public key.
    package let keys: JSONMap<String>

    /// Signatures of the key, calculated using the process described at Signing JSON. Optional for the master
    /// signing key. Other keys must be signed by the user's master signing key.
    package let signatures: JSONObject?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        userId: UserId,
        usage: [UploadCrossSigningKeysRequestSelfSigningKeyUsage],
        keys: JSONMap<String>,
        signatures: JSONObject? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.userId = userId
        self.usage = usage
        self.keys = keys
        self.signatures = signatures
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        userId = try json.decode(UserId.self, at: "user_id")
        usage = try json.decode([UploadCrossSigningKeysRequestSelfSigningKeyUsage].self, at: "usage")
        keys = try json.decode(JSONMap<String>.self, at: "keys")
        signatures = try json.decodeOptional(JSONObject.self, at: "signatures")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "user_id", value: userId.jsonValue()),
                JSONObject.Member(key: "usage", value: usage.jsonValue()),
                JSONObject.Member(key: "keys", value: keys.jsonValue()),
                signatures.map { JSONObject.Member(key: "signatures", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["user_id", "usage", "keys", "signatures"]
}

/// Optional. The user's user-signing key. Must be signed by the accompanying master signing key, or by the
/// user's most recently uploaded master signing key if no master signing key is included in the request.
package struct UploadCrossSigningKeysRequestUserSigningKey: JSONCodable, Equatable {
    /// The ID of the user the key belongs to.
    package let userId: UserId

    /// What the key is used for.
    package let usage: [UploadCrossSigningKeysRequestUserSigningKeyUsage]

    /// The public key. The object must have exactly one property, whose name is in the form
    /// <algorithm>:<unpadded_base64_public_key>, and whose value is the unpadded base64 public key.
    package let keys: JSONMap<String>

    /// Signatures of the key, calculated using the process described at Signing JSON. Optional for the master
    /// signing key. Other keys must be signed by the user's master signing key.
    package let signatures: JSONObject?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        userId: UserId,
        usage: [UploadCrossSigningKeysRequestUserSigningKeyUsage],
        keys: JSONMap<String>,
        signatures: JSONObject? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.userId = userId
        self.usage = usage
        self.keys = keys
        self.signatures = signatures
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        userId = try json.decode(UserId.self, at: "user_id")
        usage = try json.decode([UploadCrossSigningKeysRequestUserSigningKeyUsage].self, at: "usage")
        keys = try json.decode(JSONMap<String>.self, at: "keys")
        signatures = try json.decodeOptional(JSONObject.self, at: "signatures")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "user_id", value: userId.jsonValue()),
                JSONObject.Member(key: "usage", value: usage.jsonValue()),
                JSONObject.Member(key: "keys", value: keys.jsonValue()),
                signatures.map { JSONObject.Member(key: "signatures", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["user_id", "usage", "keys", "signatures"]
}

/// Additional authentication information for the user-interactive authentication API.
package struct UploadCrossSigningKeysRequestAuth: JSONCodable, Equatable {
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

/// A JSON object defined by the specification (UploadCrossSigningKeysRequest).
package struct UploadCrossSigningKeysRequest: JSONCodable, Equatable {
    /// Optional. The user's master signing key.
    package let masterKey: UploadCrossSigningKeysRequestMasterKey?

    /// Optional. The user's self-signing key. Must be signed by the accompanying master signing key, or by
    /// the user's most recently uploaded master signing key if no master signing key is included in the
    /// request.
    package let selfSigningKey: UploadCrossSigningKeysRequestSelfSigningKey?

    /// Optional. The user's user-signing key. Must be signed by the accompanying master signing key, or by
    /// the user's most recently uploaded master signing key if no master signing key is included in the
    /// request.
    package let userSigningKey: UploadCrossSigningKeysRequestUserSigningKey?

    /// Additional authentication information for the user-interactive authentication API.
    package let authValue: UploadCrossSigningKeysRequestAuth?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        masterKey: UploadCrossSigningKeysRequestMasterKey? = nil,
        selfSigningKey: UploadCrossSigningKeysRequestSelfSigningKey? = nil,
        userSigningKey: UploadCrossSigningKeysRequestUserSigningKey? = nil,
        authValue: UploadCrossSigningKeysRequestAuth? = nil,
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
        masterKey = try json.decodeOptional(UploadCrossSigningKeysRequestMasterKey.self, at: "master_key")
        selfSigningKey = try json.decodeOptional(UploadCrossSigningKeysRequestSelfSigningKey.self, at: "self_signing_key")
        userSigningKey = try json.decodeOptional(UploadCrossSigningKeysRequestUserSigningKey.self, at: "user_signing_key")
        authValue = try json.decodeOptional(UploadCrossSigningKeysRequestAuth.self, at: "auth")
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

/// The values of the UploadCrossSigningKeysRequestMasterKeyUsage field; other values are kept verbatim.
package enum UploadCrossSigningKeysRequestMasterKeyUsage: OpenStringEnum {
    /// `master`.
    case master
    /// `self_signing`.
    case selfSigning
    /// `user_signing`.
    case userSigning
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [UploadCrossSigningKeysRequestMasterKeyUsage] { [.master, .selfSigning, .userSigning] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .master: "master"
        case .selfSigning: "self_signing"
        case .userSigning: "user_signing"
        case .unknown(let value): value
        }
    }
}

/// The values of the UploadCrossSigningKeysRequestSelfSigningKeyUsage field; other values are kept verbatim.
package enum UploadCrossSigningKeysRequestSelfSigningKeyUsage: OpenStringEnum {
    /// `master`.
    case master
    /// `self_signing`.
    case selfSigning
    /// `user_signing`.
    case userSigning
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [UploadCrossSigningKeysRequestSelfSigningKeyUsage] { [.master, .selfSigning, .userSigning] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .master: "master"
        case .selfSigning: "self_signing"
        case .userSigning: "user_signing"
        case .unknown(let value): value
        }
    }
}

/// The values of the UploadCrossSigningKeysRequestUserSigningKeyUsage field; other values are kept verbatim.
package enum UploadCrossSigningKeysRequestUserSigningKeyUsage: OpenStringEnum {
    /// `master`.
    case master
    /// `self_signing`.
    case selfSigning
    /// `user_signing`.
    case userSigning
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [UploadCrossSigningKeysRequestUserSigningKeyUsage] { [.master, .selfSigning, .userSigning] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .master: "master"
        case .selfSigning: "self_signing"
        case .userSigning: "user_signing"
        case .unknown(let value): value
        }
    }
}
