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

/// The JSON request body of queryKeys.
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

/// The 200 response of queryKeys.
package struct QueryKeysResponse: JSONCodable, Equatable {
    /// If any remote homeservers could not be reached, they are recorded here. The names of the properties
    /// are the names of the unreachable servers.
    package let failures: JSONMap<JSONObject>?

    /// Information on the queried devices. A map from user ID, to a map from device ID to device information.
    /// For each device, the information returned will be the same as uploaded via /keys/upload, with the
    /// addition of an unsigned property.
    package let deviceKeys: JSONMap<JSONMap<DeviceKeysObject>>?

    /// Information on the master signing keys of the queried users. A map from user ID, to master signing key
    /// information. For each key, the information returned will be the same as uploaded via
    /// /keys/device_signing/upload, along with the signatures uploaded via /keys/signatures/upload that the
    /// requesting user is allowed to see.
    package let masterKeys: JSONMap<CrossSigningKeyObject>?

    /// Information on the self-signing keys of the queried users. A map from user ID, to self-signing key
    /// information. For each key, the information returned will be the same as uploaded via
    /// /keys/device_signing/upload.
    package let selfSigningKeys: JSONMap<CrossSigningKeyObject>?

    /// Information on the user-signing key of the user making the request, if they queried their own device
    /// information. A map from user ID, to user-signing key information. The information returned will be the
    /// same as uploaded via /keys/device_signing/upload.
    package let userSigningKeys: JSONMap<CrossSigningKeyObject>?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        failures: JSONMap<JSONObject>? = nil,
        deviceKeys: JSONMap<JSONMap<DeviceKeysObject>>? = nil,
        masterKeys: JSONMap<CrossSigningKeyObject>? = nil,
        selfSigningKeys: JSONMap<CrossSigningKeyObject>? = nil,
        userSigningKeys: JSONMap<CrossSigningKeyObject>? = nil,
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
        deviceKeys = try json.decodeOptional(JSONMap<JSONMap<DeviceKeysObject>>.self, at: "device_keys")
        masterKeys = try json.decodeOptional(JSONMap<CrossSigningKeyObject>.self, at: "master_keys")
        selfSigningKeys = try json.decodeOptional(JSONMap<CrossSigningKeyObject>.self, at: "self_signing_keys")
        userSigningKeys = try json.decodeOptional(JSONMap<CrossSigningKeyObject>.self, at: "user_signing_keys")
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
