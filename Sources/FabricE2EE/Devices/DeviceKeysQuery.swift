package import FabricAPI
package import FabricCore
package import FabricJSON
package import FabricProtocol

/// `POST /keys/query` with a response decoded item by item (EI 1.14, backbone 8.2).
///
/// The generated `QueryKeys` decodes `device_keys` as one map of typed objects, so one malformed device of
/// any user fails the whole response and every user of the batch stays unqueried: a single hostile or buggy
/// device could stop all device tracking (C47). This endpoint is the same operation with the same metadata,
/// whose response keeps every device and cross-signing key as a `Decoded` item; a malformed item is refused
/// alone.
///
/// ```swift
/// let received = try await sender.send(DeviceKeysQuery(users: batch.map(\.user)), scope: scope, options: options)
/// ```
package struct DeviceKeysQuery: SpecEndpoint, ReadEndpoint, Equatable {
    /// The per-item response.
    package typealias Response = DeviceKeysQueryResult
    /// `queryKeys`.
    package static let operation = OperationID.queryKeys
    /// `POST`.
    package static let method = HTTPMethod.post
    /// Needs the access token.
    package static let auth = AuthRequirement.accessToken
    /// A read.
    package static let effect = EffectClass.read
    /// The key pool.
    package static let rateClass = RateClass.keys
    /// `/_matrix/client/v3`.
    package static let base = APIBase.clientV3
    /// The spec's path.
    package static let pathTemplate = "/keys/query"

    /// The users whose lists are asked for, all devices each.
    package let users: [UserId]

    /// How long the server may wait for remote servers, the spec's `timeout` (EI 1.14: 10 s).
    package static let serverTimeoutMilliseconds: Int64 = 10_000

    /// A query for every device of `users`.
    package init(users: [UserId]) {
        self.users = users
    }

    /// `/keys/query`.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("keys"), .literal("query")])
    }

    /// No query items.
    package var query: [QueryItem] { [] }

    /// `{"timeout": 10000, "device_keys": {user: []}}`.
    package var body: RequestBody {
        let members = users.map { JSONObject.Member(key: JSONKey($0.rawValue), value: .array([])) }
        let request: JSONValue = [
            "timeout": .number(JSONNumber(Self.serverTimeoutMilliseconds)), "device_keys": .object(JSONObject(members: members)),
        ]
        return .json(EncodedJSON(request))
    }

    /// The standard deadlines.
    package var timeout: TimeoutProfile { .standard }

    /// Decodes the response item by item.
    package static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> DeviceKeysQueryResult {
        try ResponseDecoding.decode(DeviceKeysQueryResult.self, from: response)
    }
}

/// A `/keys/query` response with every device and key as its own decoded item.
package struct DeviceKeysQueryResult: Sendable, Equatable, JSONDecodable {
    /// The server names `failures` lists.
    package let failedServers: Set<String>
    /// `device_keys`: per user, per device ID, the decoded object.
    package let devices: [UserId: [DeviceId: Decoded<DeviceKeysObject>]]
    /// `master_keys` per user.
    package let masterKeys: [UserId: Decoded<CrossSigningKeyObject>]
    /// `self_signing_keys` per user.
    package let selfSigningKeys: [UserId: Decoded<CrossSigningKeyObject>]
    /// `user_signing_keys` per user.
    package let userSigningKeys: [UserId: Decoded<CrossSigningKeyObject>]

    /// A result from its parts.
    package init(
        failedServers: Set<String>, devices: [UserId: [DeviceId: Decoded<DeviceKeysObject>]],
        masterKeys: [UserId: Decoded<CrossSigningKeyObject>], selfSigningKeys: [UserId: Decoded<CrossSigningKeyObject>],
        userSigningKeys: [UserId: Decoded<CrossSigningKeyObject>]
    ) {
        self.failedServers = failedServers
        self.devices = devices
        self.masterKeys = masterKeys
        self.selfSigningKeys = selfSigningKeys
        self.userSigningKeys = userSigningKeys
    }

    /// Decodes the response; only a body that is not an object, or a section of the wrong JSON kind, fails.
    /// Members whose keys are not user or device IDs are skipped.
    package init(json: JSONView) throws(JSONDecodingError) {
        failedServers = Set(try json["failures"].map { view throws(JSONDecodingError) in try view.members().map(\.key.rawValue) } ?? [])
        var devices: [UserId: [DeviceId: Decoded<DeviceKeysObject>]] = [:]
        for member in try json["device_keys"]?.members() ?? [] {
            guard let user = try? UserId(member.key.rawValue), member.value.kind == .object else {
                continue
            }
            var listed: [DeviceId: Decoded<DeviceKeysObject>] = [:]
            for device in try member.value.members() {
                guard let id = try? DeviceId(device.key.rawValue) else {
                    continue
                }
                listed[id] = Decoded<DeviceKeysObject>.decode(from: device.value)
            }
            devices[user] = listed
        }
        self.devices = devices
        masterKeys = try Self.keys(json["master_keys"])
        selfSigningKeys = try Self.keys(json["self_signing_keys"])
        userSigningKeys = try Self.keys(json["user_signing_keys"])
    }

    /// The cross-signing keys of one section, by user.
    private static func keys(_ section: JSONView?) throws(JSONDecodingError) -> [UserId: Decoded<CrossSigningKeyObject>] {
        var keys: [UserId: Decoded<CrossSigningKeyObject>] = [:]
        for member in try section?.members() ?? [] {
            guard let user = try? UserId(member.key.rawValue) else {
                continue
            }
            keys[user] = Decoded<CrossSigningKeyObject>.decode(from: member.value)
        }
        return keys
    }
}
