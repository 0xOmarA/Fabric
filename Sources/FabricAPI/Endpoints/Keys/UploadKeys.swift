package import FabricCore
package import FabricJSON

/// Upload end-to-end encryption keys.
///
/// `POST /_matrix/client/v3/keys/upload`
package struct UploadKeys: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = UploadKeysResponse
    /// The operation.
    package static let operation = OperationID.uploadKeys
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
    package static let pathTemplate = "/keys/upload"

    /// The JSON request body.
    package let request: UploadKeysRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        request: UploadKeysRequest = UploadKeysRequest()
    ) {
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("keys"), .literal("upload")])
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

/// Identity keys for the device. May be absent if no new identity keys are required.
package struct UploadKeysRequestDeviceKeys: JSONCodable, Equatable {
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

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        userId: UserId,
        deviceId: DeviceId,
        algorithms: [String],
        keys: JSONMap<String>,
        signatures: JSONMap<JSONMap<String>>,
        extensions: JSONObject = JSONObject()
    ) {
        self.userId = userId
        self.deviceId = deviceId
        self.algorithms = algorithms
        self.keys = keys
        self.signatures = signatures
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        userId = try json.decode(UserId.self, at: "user_id")
        deviceId = try json.decode(DeviceId.self, at: "device_id")
        algorithms = try json.decode([String].self, at: "algorithms")
        keys = try json.decode(JSONMap<String>.self, at: "keys")
        signatures = try json.decode(JSONMap<JSONMap<String>>.self, at: "signatures")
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
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["user_id", "device_id", "algorithms", "keys", "signatures"]
}

/// A JSON object defined by the specification (UploadKeysRequest).
package struct UploadKeysRequest: JSONCodable, Equatable {
    /// Identity keys for the device. May be absent if no new identity keys are required.
    package let deviceKeys: UploadKeysRequestDeviceKeys?

    /// One-time public keys for "pre-key" messages. The names of the properties should be in the format
    /// <algorithm>:<key_id>. The format of the key is determined by the key algorithm.
    package let oneTimeKeys: JSONMap<JSONValue>?

    /// The public key which should be used if the device's one-time keys are exhausted. The fallback key is
    /// not deleted once used, but should be replaced when additional one-time keys are being uploaded. The
    /// server will notify the client of the fallback key being used through /sync.
    package let fallbackKeys: JSONMap<JSONValue>?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        deviceKeys: UploadKeysRequestDeviceKeys? = nil,
        oneTimeKeys: JSONMap<JSONValue>? = nil,
        fallbackKeys: JSONMap<JSONValue>? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.deviceKeys = deviceKeys
        self.oneTimeKeys = oneTimeKeys
        self.fallbackKeys = fallbackKeys
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        deviceKeys = try json.decodeOptional(UploadKeysRequestDeviceKeys.self, at: "device_keys")
        oneTimeKeys = try json.decodeOptional(JSONMap<JSONValue>.self, at: "one_time_keys")
        fallbackKeys = try json.decodeOptional(JSONMap<JSONValue>.self, at: "fallback_keys")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                deviceKeys.map { JSONObject.Member(key: "device_keys", value: $0.jsonValue()) },
                oneTimeKeys.map { JSONObject.Member(key: "one_time_keys", value: $0.jsonValue()) },
                fallbackKeys.map { JSONObject.Member(key: "fallback_keys", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["device_keys", "one_time_keys", "fallback_keys"]
}

/// A JSON object defined by the specification (UploadKeysResponse).
package struct UploadKeysResponse: JSONCodable, Equatable {
    /// For each key algorithm, the number of unclaimed one-time keys of that type currently held on the
    /// server for this device. If an algorithm is not listed, the count for that algorithm is to be assumed
    /// zero.
    package let oneTimeKeyCounts: JSONMap<Int64>

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        oneTimeKeyCounts: JSONMap<Int64>,
        extensions: JSONObject = JSONObject()
    ) {
        self.oneTimeKeyCounts = oneTimeKeyCounts
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        oneTimeKeyCounts = try json.decode(JSONMap<Int64>.self, at: "one_time_key_counts")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "one_time_key_counts", value: oneTimeKeyCounts.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["one_time_key_counts"]
}
