package import FabricAPI
package import FabricCore
package import FabricJSON
package import FabricProtocol

/// `POST /keys/claim` with a response decoded device by device (EI 1.15, backbone 8.2).
///
/// The generated `ClaimKeys` decodes the whole `one_time_keys` map at once and keeps the keys only as JSON
/// values; this endpoint is the same operation with the same metadata whose result keeps each claimed key
/// as its own `Decoded` item with the bytes it arrived in, so one malformed key is refused alone and the
/// signature is checked over exactly what the server sent.
///
/// ```swift
/// let received = try await sender.send(KeysClaim(devices: targets), scope: scope, options: options)
/// ```
package struct KeysClaim: SpecEndpoint, Equatable {
    /// The per-device result.
    package typealias Response = KeysClaimResult
    /// `claimKeys`.
    package static let operation = OperationID.claimKeys
    /// `POST`.
    package static let method = HTTPMethod.post
    /// Needs the access token.
    package static let auth = AuthRequirement.accessToken
    /// Each attempt consumes keys on the server.
    package static let effect = EffectClass.nonIdempotentWrite
    /// The key pool.
    package static let rateClass = RateClass.keys
    /// `/_matrix/client/v3`.
    package static let base = APIBase.clientV3
    /// The spec's path.
    package static let pathTemplate = "/keys/claim"
    /// How long the server may wait for remote servers, the spec's `timeout` (EI 1.15: 10 s).
    package static let serverTimeoutMilliseconds: Int64 = 10_000
    /// The algorithm claimed.
    package static let algorithm = "signed_curve25519"

    /// The devices claimed for, one key each.
    package let devices: [ToDeviceRecipient]

    /// A claim of one `signed_curve25519` key for each of `devices`.
    package init(devices: [ToDeviceRecipient]) {
        self.devices = devices
    }

    /// `/keys/claim`.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("keys"), .literal("claim")])
    }

    /// No query items.
    package var query: [QueryItem] { [] }

    /// `{"timeout": 10000, "one_time_keys": {user: {device: "signed_curve25519"}}}`, users and devices in order.
    package var body: RequestBody {
        var users: [UserId: JSONObject] = [:]
        var order: [UserId] = []
        for device in devices {
            if users[device.user] == nil {
                order.append(device.user)
            }
            users[device.user, default: JSONObject()][JSONKey(device.device.rawValue)] = .string(Self.algorithm)
        }
        let members = order.map { JSONObject.Member(key: JSONKey($0.rawValue), value: .object(users[$0] ?? JSONObject())) }
        let request: JSONValue = [
            "timeout": .number(JSONNumber(Self.serverTimeoutMilliseconds)), "one_time_keys": .object(JSONObject(members: members)),
        ]
        return .json(EncodedJSON(request))
    }

    /// The standard deadlines.
    package var timeout: TimeoutProfile { .standard }

    /// Decodes the response device by device.
    package static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> KeysClaimResult {
        try ResponseDecoding.decode(KeysClaimResult.self, from: response)
    }
}

/// A `/keys/claim` response with every claimed key as its own decoded item.
package struct KeysClaimResult: Sendable, Equatable, JSONDecodable {
    /// The server names `failures` lists.
    package let failedServers: Set<String>
    /// Per user, per device, the claimed keys by key ID (`signed_curve25519:<id>`).
    package let keys: [UserId: [DeviceId: [ClaimedKeyEntry]]]

    /// A result from its parts.
    package init(failedServers: Set<String>, keys: [UserId: [DeviceId: [ClaimedKeyEntry]]]) {
        self.failedServers = failedServers
        self.keys = keys
    }

    /// Decodes the response; only a body that is not an object, or a section of the wrong JSON kind, fails.
    /// Members whose keys are not user or device IDs are skipped.
    package init(json: JSONView) throws(JSONDecodingError) {
        failedServers = Set(try json["failures"].map { view throws(JSONDecodingError) in try view.members().map(\.key.rawValue) } ?? [])
        var keys: [UserId: [DeviceId: [ClaimedKeyEntry]]] = [:]
        for user in try json["one_time_keys"]?.members() ?? [] {
            guard let userId = try? UserId(user.key.rawValue), user.value.kind == .object else {
                continue
            }
            var devices: [DeviceId: [ClaimedKeyEntry]] = [:]
            for device in try user.value.members() where device.value.kind == .object {
                guard let deviceId = try? DeviceId(device.key.rawValue) else {
                    continue
                }
                devices[deviceId] = try device.value.members().map { entry in
                    ClaimedKeyEntry(id: entry.key.rawValue, key: Decoded<ClaimedKey>.decode(from: entry.value))
                }
            }
            keys[userId] = devices
        }
        self.keys = keys
    }
}

/// One claimed key with the ID the server listed it under.
package struct ClaimedKeyEntry: Sendable, Equatable {
    /// `<algorithm>:<key id>`.
    package let id: String
    /// The key object as decoded.
    package let key: Decoded<ClaimedKey>
}
