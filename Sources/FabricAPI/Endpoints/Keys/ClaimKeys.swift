package import FabricJSON

/// Claim one-time encryption keys.
///
/// `POST /_matrix/client/v3/keys/claim`
package struct ClaimKeys: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = ClaimKeysResponse
    /// The operation.
    package static let operation = OperationID.claimKeys
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.nonIdempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.keys
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/keys/claim"

    /// The JSON request body.
    package let request: ClaimKeysRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        request: ClaimKeysRequest
    ) {
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("keys"), .literal("claim")])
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

/// A JSON object defined by the specification (ClaimKeysRequest).
package struct ClaimKeysRequest: JSONCodable, Equatable {
    /// The time (in milliseconds) to wait when downloading keys from remote servers. 10 seconds is the
    /// recommended default.
    package let timeoutValue: Int64?

    /// The keys to be claimed. A map from user ID, to a map from device ID to algorithm name.
    package let oneTimeKeys: JSONMap<JSONMap<String>>

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        timeoutValue: Int64? = nil,
        oneTimeKeys: JSONMap<JSONMap<String>>,
        extensions: JSONObject = JSONObject()
    ) {
        self.timeoutValue = timeoutValue
        self.oneTimeKeys = oneTimeKeys
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        timeoutValue = try json.decodeOptional(Int64.self, at: "timeout")
        oneTimeKeys = try json.decode(JSONMap<JSONMap<String>>.self, at: "one_time_keys")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                timeoutValue.map { JSONObject.Member(key: "timeout", value: $0.jsonValue()) },
                JSONObject.Member(key: "one_time_keys", value: oneTimeKeys.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["timeout", "one_time_keys"]
}

/// A JSON object defined by the specification (ClaimKeysResponse).
package struct ClaimKeysResponse: JSONCodable, Equatable {
    /// If any remote homeservers could not be reached, they are recorded here. The names of the properties
    /// are the names of the unreachable servers.
    package let failures: JSONMap<JSONObject>?

    /// One-time keys for the queried devices. A map from user ID, to a map from devices to a map from
    /// <algorithm>:<key_id> to the key object.
    package let oneTimeKeys: JSONMap<JSONMap<JSONMap<JSONValue>>>

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        failures: JSONMap<JSONObject>? = nil,
        oneTimeKeys: JSONMap<JSONMap<JSONMap<JSONValue>>>,
        extensions: JSONObject = JSONObject()
    ) {
        self.failures = failures
        self.oneTimeKeys = oneTimeKeys
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        failures = try json.decodeOptional(JSONMap<JSONObject>.self, at: "failures")
        oneTimeKeys = try json.decode(JSONMap<JSONMap<JSONMap<JSONValue>>>.self, at: "one_time_keys")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                failures.map { JSONObject.Member(key: "failures", value: $0.jsonValue()) },
                JSONObject.Member(key: "one_time_keys", value: oneTimeKeys.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["failures", "one_time_keys"]
}
