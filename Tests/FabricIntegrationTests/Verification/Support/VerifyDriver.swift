import FabricAPI
import FabricCore
import FabricJSON
import FabricTestHarness

/// The EI verification driver (`Tests/Peers/EI/ext_ei_verify.py`, EI 4.4): a nio peer that is another device of
/// a user and speaks the key verification framework, SAS (vodozemac's `Sas`, the v2 MAC) and secret sharing
/// composed from the spec text. Level L3 for the framework, L2 for the SAS arithmetic and MACs (vodozemac), L1
/// for Olm (nio).
struct VerifyDriver: Sendable {
    /// The nio peer.
    let nio: NioPeer

    /// The account (user and device) the driver acts as.
    var account: TestAccount { nio.account }

    /// Publishes a cross-signing identity for the driver's user (replacing one with the password) and, unless
    /// `signSelf` is false, signs the driver's device with it.
    func identity(signSelf: Bool = true, password: String? = nil) async throws -> DriverIdentity {
        var arguments: JSONValue = ["sign_self": .bool(signSelf)]
        if let password, case .object(var object) = arguments {
            object["password"] = .string(password)
            arguments = .object(object)
        }
        let result = try await nio.peer.send("ext_ei_verify_identity", arguments)
        let seeds = try result.member("seeds")
        return DriverIdentity(
            master: try result.decode(String.self, at: "master"), selfSigning: try result.decode(String.self, at: "self_signing"),
            userSigning: try result.decode(String.self, at: "user_signing"), deviceKey: try result.decode(String.self, at: "device_key"),
            masterSeed: try seeds.decode(String.self, at: "m.cross_signing.master"),
            selfSigningSeed: try seeds.decode(String.self, at: "m.cross_signing.self_signing"),
            userSigningSeed: try seeds.decode(String.self, at: "m.cross_signing.user_signing"))
    }

    /// The driver device's Ed25519 key.
    func deviceKey() async throws -> String {
        try await nio.peer.send("ext_ei_verify_device_key").decode(String.self, at: "key")
    }

    /// Signs one of the user's devices with the held self-signing key.
    func signDevice(_ device: DeviceId) async throws {
        _ = try await nio.peer.send("ext_ei_verify_sign_device", ["device_id": .string(device.rawValue)])
    }

    /// Sends one plaintext to-device event.
    func send(_ type: String, to user: UserId, device: DeviceId, content: JSONValue) async throws {
        _ = try await nio.peer.send(
            "ext_ei_verify_send", ["type": .string(type), "user": .string(user.rawValue), "device": .string(device.rawValue), "content": content])
    }

    /// The next to-device event of `type` (in flow `txn` when given), syncing until it arrives.
    func await(_ type: String, flow txn: String? = nil, timeout: Duration = .seconds(30)) async throws -> JSONValue {
        var arguments: [JSONObject.Member] = [
            JSONObject.Member(key: "type", value: .string(type)),
            JSONObject.Member(key: "timeout_s", value: .number(JSONNumber(timeout.wholeMilliseconds / 1000))),
        ]
        if let txn {
            arguments.append(JSONObject.Member(key: "txn", value: .string(txn)))
        }
        return try await nio.peer.send("ext_ei_verify_await", .object(JSONObject(members: arguments)), timeout: timeout + .seconds(30))
            .member("content").value()
    }

    /// Syncs once (a long poll of `wait`) and returns the types of every to-device event not consumed yet.
    func drain(wait: Duration = .zero) async throws -> [String] {
        let result = try await nio.peer.send("ext_ei_verify_drain", ["timeout_s": .number(JSONNumber(wait.wholeMilliseconds / 1000))])
        return try result.member("events").elements().map { try $0.decode(String.self, at: "type") }
    }

    /// A new SAS for the flow; its ephemeral public key.
    func sasCreate(_ txn: String) async throws -> String {
        try await nio.peer.send("ext_ei_sas_create", ["txn": .string(txn)]).decode(String.self, at: "key")
    }

    /// The accept commitment over the driver's key and `start`.
    func sasCommitment(_ txn: String, start: JSONValue) async throws -> String {
        try await nio.peer.send("ext_ei_sas_commitment", ["txn": .string(txn), "start": start]).decode(String.self, at: "commitment")
    }

    /// Whether `commitment` is the one `key` and `start` produce.
    func sasCheckCommitment(key: String, start: JSONValue, commitment: String) async throws -> Bool {
        try await nio.peer.send(
            "ext_ei_sas_check_commitment", ["key": .string(key), "start": start, "commitment": .string(commitment)]
        ).decode(Bool.self, at: "accepted")
    }

    /// Establishes the shared secret with the peer's ephemeral key.
    func sasEstablish(_ txn: String, key: String) async throws {
        _ = try await nio.peer.send("ext_ei_sas_establish", ["txn": .string(txn), "key": .string(key)])
    }

    /// The codes the driver computes for the exchange.
    func sasCodes(_ txn: String, starter: SasSideKeys, accepter: SasSideKeys) async throws -> DriverCodes {
        let result = try await nio.peer.send("ext_ei_sas_codes", ["txn": .string(txn), "starter": starter.json, "accepter": accepter.json])
        return DriverCodes(emoji: try result.decode([Int64].self, at: "emoji").map(Int.init), decimals: try result.decode([Int64].self, at: "decimals").map(Int.init))
    }

    /// An `m.key.verification.mac` content MACing `keys` (key ID and key text); `listed` replaces the key-ID
    /// list for crafted messages.
    func sasMac(_ txn: String, sender: [String], receiver: [String], keys: [MacEntry], listed: [String]? = nil) async throws -> JSONValue {
        var arguments: [JSONObject.Member] = [
            JSONObject.Member(key: "txn", value: .string(txn)),
            JSONObject.Member(key: "sender", value: .array(sender.map { .string($0) })),
            JSONObject.Member(key: "receiver", value: .array(receiver.map { .string($0) })),
            JSONObject.Member(key: "keys", value: .array(keys.map { [.string($0.id), .string($0.value)] })),
        ]
        if let listed {
            arguments.append(JSONObject.Member(key: "listed", value: .array(listed.map { .string($0) })))
        }
        return try await nio.peer.send("ext_ei_sas_mac", .object(JSONObject(members: arguments))).member("content").value()
    }

    /// Whether vodozemac accepts the MAC message Fabric sent, against the driver's copies of its keys.
    func sasCheckMac(_ txn: String, sender: [String], receiver: [String], mac: JSONValue, expected: [MacEntry]) async throws -> Bool {
        let members = expected.map { JSONObject.Member(key: JSONKey($0.id), value: .string($0.value)) }
        return try await nio.peer.send(
            "ext_ei_sas_check_mac",
            [
                "txn": .string(txn), "sender": .array(sender.map { .string($0) }), "receiver": .array(receiver.map { .string($0) }), "mac": mac,
                "expected": .object(JSONObject(members: members)),
            ]
        ).decode(Bool.self, at: "accepted")
    }

    /// Sends a plaintext `m.secret.request`; its request ID.
    func secretRequest(_ name: String, to user: UserId, device: DeviceId) async throws -> String {
        try await nio.peer.send(
            "ext_ei_secret_request", ["name": .string(name), "user": .string(user.rawValue), "device": .string(device.rawValue)]
        ).decode(String.self, at: "request_id")
    }

    /// Sends the held secret `name` Olm-encrypted, answering `requestID`.
    func secretSend(_ name: String, answering requestID: String, to user: UserId, device: DeviceId) async throws {
        _ = try await nio.peer.send(
            "ext_ei_secret_send",
            ["request_id": .string(requestID), "name": .string(name), "user": .string(user.rawValue), "device": .string(device.rawValue)])
    }

    /// The secret that answered `requestID`, if one arrived within `timeout`.
    func secretReceived(_ requestID: String, timeout: Duration = .seconds(8)) async throws -> String? {
        let result = try await nio.peer.send(
            "ext_ei_secret_received", ["request_id": .string(requestID), "timeout_s": .number(JSONNumber(timeout.wholeMilliseconds / 1000))],
            timeout: timeout + .seconds(30))
        return try result.decode(Bool.self, at: "received") ? try result.decode(String.self, at: "secret") : nil
    }
}

/// What the driver published.
struct DriverIdentity: Sendable {
    /// The master public key (unpadded Base64).
    let master: String
    /// The self-signing public key.
    let selfSigning: String
    /// The user-signing public key.
    let userSigning: String
    /// The driver device's Ed25519 key.
    let deviceKey: String
    /// The master private key seed.
    let masterSeed: String
    /// The self-signing private key seed.
    let selfSigningSeed: String
    /// The user-signing private key seed.
    let userSigningSeed: String
}

/// One side of a SAS exchange as the driver's HKDF info names it.
struct SasSideKeys: Sendable {
    /// The user.
    let user: UserId
    /// The device.
    let device: DeviceId
    /// The ephemeral public key.
    let key: String

    /// The JSON array `[user, device, key]`.
    var json: JSONValue {
        [.string(user.rawValue), .string(device.rawValue), .string(key)]
    }
}

/// The codes the driver computed.
struct DriverCodes: Sendable, Equatable {
    /// The seven emoji table indices.
    let emoji: [Int]
    /// The three numbers.
    let decimals: [Int]
}

/// One key of a MAC message.
struct MacEntry: Sendable {
    /// The key ID.
    let id: String
    /// The key text.
    let value: String
}
