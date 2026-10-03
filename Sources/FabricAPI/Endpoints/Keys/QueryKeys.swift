package import FabricCore
package import FabricJSON
package import FabricProtocol

/// Download device identity keys.
///
/// `POST /_matrix/client/v3/keys/query`
package struct QueryKeys: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = QueryKeysResponse
    /// The operation.
    package static let operation = OperationID.queryKeys
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.keys
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/keys/query"

    /// The JSON request body.
    package let request: QueryKeysRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        request: QueryKeysRequest
    ) {
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("keys"), .literal("query")])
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

/// A JSON object defined by the specification (QueryKeysRequest).
package struct QueryKeysRequest: JSONCodable, Equatable {
    /// The time (in milliseconds) to wait when downloading keys from remote servers. 10 seconds is the
    /// recommended default.
    package let timeoutValue: Int64?

    /// The keys to be downloaded. A map from user ID, to a list of device IDs, or to an empty list to
    /// indicate all devices for the corresponding user.
    package let deviceKeys: JSONMap<[String]>

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        timeoutValue: Int64? = nil,
        deviceKeys: JSONMap<[String]>,
        extensions: JSONObject = JSONObject()
    ) {
        self.timeoutValue = timeoutValue
        self.deviceKeys = deviceKeys
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        timeoutValue = try json.decodeOptional(Int64.self, at: "timeout")
        deviceKeys = try json.decode(JSONMap<[String]>.self, at: "device_keys")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                timeoutValue.map { JSONObject.Member(key: "timeout", value: $0.jsonValue()) },
                JSONObject.Member(key: "device_keys", value: deviceKeys.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["timeout", "device_keys"]
}

/// Additional data added to the device key information by intermediate servers, and not covered by the
/// signatures.
package struct QueryKeysResponseDeviceKeysValueValueUnsigned: JSONCodable, Equatable {
    /// The display name which the user set on the device.
    package let deviceDisplayName: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        deviceDisplayName: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.deviceDisplayName = deviceDisplayName
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        deviceDisplayName = try json.decodeOptional(String.self, at: "device_display_name")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                deviceDisplayName.map { JSONObject.Member(key: "device_display_name", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["device_display_name"]
}

/// Device identity keys
package struct QueryKeysResponseDeviceKeysValueValue: JSONCodable, Equatable {
    /// The ID of the user the device belongs to. Must match the user ID used when logging in.
    package let userId: UserId

    /// The ID of the device these keys belong to. Must match the device ID used when logging in.
    package let deviceId: DeviceId

    /// The encryption algorithms supported by this device.
    package let algorithms: [String]

    /// Public identity keys. The names of the properties should be in the format <algorithm>:<device_id>. The
    /// keys themselves should be encoded as specified by the key algorithm.
    package let keys: JSONMap<String>

    /// Signatures for the device key object. A map from user ID, to a map from <algorithm>:<device_id> to the
    /// signature.
    package let signatures: JSONMap<JSONMap<String>>

    /// Additional data added to the device key information by intermediate servers, and not covered by the
    /// signatures.
    package let unsigned: QueryKeysResponseDeviceKeysValueValueUnsigned?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        userId: UserId,
        deviceId: DeviceId,
        algorithms: [String],
        keys: JSONMap<String>,
        signatures: JSONMap<JSONMap<String>>,
        unsigned: QueryKeysResponseDeviceKeysValueValueUnsigned? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.userId = userId
        self.deviceId = deviceId
        self.algorithms = algorithms
        self.keys = keys
        self.signatures = signatures
        self.unsigned = unsigned
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        userId = try json.decode(UserId.self, at: "user_id")
        deviceId = try json.decode(DeviceId.self, at: "device_id")
        algorithms = try json.decode([String].self, at: "algorithms")
        keys = try json.decode(JSONMap<String>.self, at: "keys")
        signatures = try json.decode(JSONMap<JSONMap<String>>.self, at: "signatures")
        unsigned = try json.decodeOptional(QueryKeysResponseDeviceKeysValueValueUnsigned.self, at: "unsigned")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "user_id", value: userId.jsonValue()),
                JSONObject.Member(key: "device_id", value: deviceId.jsonValue()),
                JSONObject.Member(key: "algorithms", value: algorithms.jsonValue()),
                JSONObject.Member(key: "keys", value: keys.jsonValue()),
                JSONObject.Member(key: "signatures", value: signatures.jsonValue()),
                unsigned.map { JSONObject.Member(key: "unsigned", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["user_id", "device_id", "algorithms", "keys", "signatures", "unsigned"]
}

/// Key used for cross signing
package struct QueryKeysResponseMasterKeysValue: JSONCodable, Equatable {
    /// The ID of the user the key belongs to.
    package let userId: UserId

    /// What the key is used for.
    package let usage: [QueryKeysResponseMasterKeysValueUsage]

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
        usage: [QueryKeysResponseMasterKeysValueUsage],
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
        usage = try json.decode([QueryKeysResponseMasterKeysValueUsage].self, at: "usage")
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

/// Key used for cross signing
package struct QueryKeysResponseSelfSigningKeysValue: JSONCodable, Equatable {
    /// The ID of the user the key belongs to.
    package let userId: UserId

    /// What the key is used for.
    package let usage: [QueryKeysResponseSelfSigningKeysValueUsage]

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
        usage: [QueryKeysResponseSelfSigningKeysValueUsage],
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
        usage = try json.decode([QueryKeysResponseSelfSigningKeysValueUsage].self, at: "usage")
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

/// Key used for cross signing
package struct QueryKeysResponseUserSigningKeysValue: JSONCodable, Equatable {
    /// The ID of the user the key belongs to.
    package let userId: UserId

    /// What the key is used for.
    package let usage: [QueryKeysResponseUserSigningKeysValueUsage]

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
        usage: [QueryKeysResponseUserSigningKeysValueUsage],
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
        usage = try json.decode([QueryKeysResponseUserSigningKeysValueUsage].self, at: "usage")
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

/// A JSON object defined by the specification (QueryKeysResponse).
package struct QueryKeysResponse: JSONCodable, Equatable {
    /// If any remote homeservers could not be reached, they are recorded here. The names of the properties
    /// are the names of the unreachable servers.
    package let failures: JSONMap<JSONObject>?

    /// Information on the queried devices. A map from user ID, to a map from device ID to device information.
    /// For each device, the information returned will be the same as uploaded via /keys/upload, with the
    /// addition of an unsigned property.
    package let deviceKeys: JSONMap<JSONMap<QueryKeysResponseDeviceKeysValueValue>>?

    /// Information on the master signing keys of the queried users. A map from user ID, to master signing key
    /// information. For each key, the information returned will be the same as uploaded via
    /// /keys/device_signing/upload, along with the signatures uploaded via /keys/signatures/upload that the
    /// requesting user is allowed to see.
    package let masterKeys: JSONMap<QueryKeysResponseMasterKeysValue>?

    /// Information on the self-signing keys of the queried users. A map from user ID, to self-signing key
    /// information. For each key, the information returned will be the same as uploaded via
    /// /keys/device_signing/upload.
    package let selfSigningKeys: JSONMap<QueryKeysResponseSelfSigningKeysValue>?

    /// Information on the user-signing key of the user making the request, if they queried their own device
    /// information. A map from user ID, to user-signing key information. The information returned will be the
    /// same as uploaded via /keys/device_signing/upload.
    package let userSigningKeys: JSONMap<QueryKeysResponseUserSigningKeysValue>?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        failures: JSONMap<JSONObject>? = nil,
        deviceKeys: JSONMap<JSONMap<QueryKeysResponseDeviceKeysValueValue>>? = nil,
        masterKeys: JSONMap<QueryKeysResponseMasterKeysValue>? = nil,
        selfSigningKeys: JSONMap<QueryKeysResponseSelfSigningKeysValue>? = nil,
        userSigningKeys: JSONMap<QueryKeysResponseUserSigningKeysValue>? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.failures = failures
        self.deviceKeys = deviceKeys
        self.masterKeys = masterKeys
        self.selfSigningKeys = selfSigningKeys
        self.userSigningKeys = userSigningKeys
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        failures = try json.decodeOptional(JSONMap<JSONObject>.self, at: "failures")
        deviceKeys = try json.decodeOptional(JSONMap<JSONMap<QueryKeysResponseDeviceKeysValueValue>>.self, at: "device_keys")
        masterKeys = try json.decodeOptional(JSONMap<QueryKeysResponseMasterKeysValue>.self, at: "master_keys")
        selfSigningKeys = try json.decodeOptional(JSONMap<QueryKeysResponseSelfSigningKeysValue>.self, at: "self_signing_keys")
        userSigningKeys = try json.decodeOptional(JSONMap<QueryKeysResponseUserSigningKeysValue>.self, at: "user_signing_keys")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                failures.map { JSONObject.Member(key: "failures", value: $0.jsonValue()) },
                deviceKeys.map { JSONObject.Member(key: "device_keys", value: $0.jsonValue()) },
                masterKeys.map { JSONObject.Member(key: "master_keys", value: $0.jsonValue()) },
                selfSigningKeys.map { JSONObject.Member(key: "self_signing_keys", value: $0.jsonValue()) },
                userSigningKeys.map { JSONObject.Member(key: "user_signing_keys", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["failures", "device_keys", "master_keys", "self_signing_keys", "user_signing_keys"]
}

/// The values of the QueryKeysResponseMasterKeysValueUsage field; other values are kept verbatim.
package enum QueryKeysResponseMasterKeysValueUsage: OpenStringEnum {
    /// `master`.
    case master
    /// `self_signing`.
    case selfSigning
    /// `user_signing`.
    case userSigning
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [QueryKeysResponseMasterKeysValueUsage] { [.master, .selfSigning, .userSigning] }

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

/// The values of the QueryKeysResponseSelfSigningKeysValueUsage field; other values are kept verbatim.
package enum QueryKeysResponseSelfSigningKeysValueUsage: OpenStringEnum {
    /// `master`.
    case master
    /// `self_signing`.
    case selfSigning
    /// `user_signing`.
    case userSigning
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [QueryKeysResponseSelfSigningKeysValueUsage] { [.master, .selfSigning, .userSigning] }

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

/// The values of the QueryKeysResponseUserSigningKeysValueUsage field; other values are kept verbatim.
package enum QueryKeysResponseUserSigningKeysValueUsage: OpenStringEnum {
    /// `master`.
    case master
    /// `self_signing`.
    case selfSigning
    /// `user_signing`.
    case userSigning
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [QueryKeysResponseUserSigningKeysValueUsage] { [.master, .selfSigning, .userSigning] }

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
