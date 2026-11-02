import FabricCore
import FabricCrypto
import FabricJSON
import FabricTestHarness
import Foundation

/// vodozemac as the verification tests' oracle (`Tests/Peers/EI/vodo_oracle.py`, EI 4.1 level L2, 4.4): the SAS
/// arithmetic (ephemeral keys, the shared secret, the short codes, the v2 MACs and the accept commitment, with the HKDF
/// info strings composed from the spec text by the oracle) and the Olm accounts and sessions of the other devices, all
/// pure functions with no network. One process serves the whole test process (`shared()`): it is launched by the first
/// test that needs it and runs until the test process ends, its standard input the lifeline, so a test pays for no
/// Python start. Its objects live in the oracle's handle table, which tests never share.
///
/// ```swift
/// let oracle = try await SasOracle.shared()
/// let sas = try await oracle.newSas()
/// let established = try await oracle.establish(sas, theirKey: fabricKey)
/// ```
struct SasOracle: Sendable {
    /// The JSON-line connection.
    let peer: JSONLinePeer

    /// The process-wide oracle, launched by its first caller.
    static func shared() async throws -> SasOracle {
        try await SharedSasOracle.instance.oracle()
    }

    /// Launches an oracle process.
    fileprivate static func launch() async throws -> SasOracle {
        let environment = HarnessEnvironment.current
        let directory = try await HarnessPool.shared.allocateDirectory(suite: "sas_oracle")
        let script = environment.peersDirectory.appending(path: "EI/vodo_oracle.py", directoryHint: .notDirectory)
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "sas_oracle", executable: environment.python, arguments: [script.path(percentEncoded: false)],
                environment: [
                    "PYTHONUNBUFFERED": "1",
                    "PYTHONPYCACHEPREFIX": environment.cacheDirectory.appending(path: "pycache", directoryHint: .isDirectory).path(percentEncoded: false),
                    "TMPDIR": directory.path(percentEncoded: false),
                ],
                logFile: directory.appending(path: "sas_oracle.log", directoryHint: .notDirectory), input: .commands, output: .lines))
        return SasOracle(peer: JSONLinePeer(process: process))
    }

    // MARK: SAS

    /// A new SAS with its ephemeral key.
    func newSas() async throws -> OracleSas {
        let result = try await peer.send("sas_new")
        return OracleSas(handle: try result.decode(Int64.self, at: "sas"), publicKey: try result.decode(String.self, at: "public_key"))
    }

    /// The shared secret of `sas` with the peer's ephemeral key `theirKey`.
    func establish(_ sas: OracleSas, theirKey: String) async throws -> OracleEstablished {
        let result = try await peer.send("sas_establish", ["sas": .number(JSONNumber(sas.handle)), "their_key": .string(theirKey)])
        guard try result.decode(Bool.self, at: "accepted") else {
            throw OracleRefusal.refused("sas_establish")
        }
        return OracleEstablished(handle: try result.decode(Int64.self, at: "established"))
    }

    /// The codes of the flow `flow` (curve25519-hkdf-sha256), `starter` having sent the start.
    func codes(_ established: OracleEstablished, starter: SasParty, accepter: SasParty, flow: String) async throws -> SasCodes {
        let result = try await peer.send(
            "sas_codes",
            [
                "established": .number(JSONNumber(established.handle)), "agreement": "curve25519-hkdf-sha256", "starter": starter.json,
                "accepter": accepter.json, "flow_id": .string(flow),
            ])
        return SasCodes(
            emoji: try result.decode([Int64].self, at: "emoji").map(Int.init), decimals: try result.decode([Int64].self, at: "decimals").map(Int.init))
    }

    /// The `hkdf-hmac-sha256.v2` MAC of `key` (named `keyId`) from `sender` to `receiver` in `flow`.
    func mac(_ established: OracleEstablished, from sender: MacParty, to receiver: MacParty, flow: String, keyId: String, key: String)
        async throws -> String
    {
        var arguments = Self.macArguments(established, from: sender, to: receiver, flow: flow)
        arguments.append(JSONObject.Member(key: "key_id", value: .string(keyId)))
        arguments.append(JSONObject.Member(key: "key", value: .string(key)))
        return try await peer.send("sas_mac", .object(JSONObject(members: arguments))).decode(String.self, at: "mac")
    }

    /// The `hkdf-hmac-sha256.v2` MAC of the sorted, comma-joined `keyIds` (`KEY_IDS`).
    func keyIdsMac(_ established: OracleEstablished, from sender: MacParty, to receiver: MacParty, flow: String, keyIds: [String]) async throws
        -> String
    {
        var arguments = Self.macArguments(established, from: sender, to: receiver, flow: flow)
        arguments.append(JSONObject.Member(key: "key_ids", value: .array(keyIds.map { .string($0) })))
        return try await peer.send("sas_mac", .object(JSONObject(members: arguments))).decode(String.self, at: "mac")
    }

    /// Whether vodozemac accepts `tag` as the MAC of `key` (or, with `keyIds`, of the key list).
    func verifyMac(_ established: OracleEstablished, from sender: MacParty, to receiver: MacParty, flow: String, input: MacInput, tag: String)
        async throws -> Bool
    {
        var arguments = Self.macArguments(established, from: sender, to: receiver, flow: flow)
        switch input {
        case .key(let id, let key):
            arguments.append(JSONObject.Member(key: "key_id", value: .string(id)))
            arguments.append(JSONObject.Member(key: "key", value: .string(key)))
        case .keyIds(let ids):
            arguments.append(JSONObject.Member(key: "key_ids", value: .array(ids.map { .string($0) })))
        }
        arguments.append(JSONObject.Member(key: "tag", value: .string(tag)))
        return try await peer.send("sas_verify_mac", .object(JSONObject(members: arguments))).decode(Bool.self, at: "accepted")
    }

    /// The accept commitment over `publicKey` and the start content `start` (canonical JSON, SHA-256).
    func commitment(publicKey: String, start: JSONValue) async throws -> String {
        try await peer.send("sas_commitment", ["public_key": .string(publicKey), "start_content": start]).decode(String.self, at: "commitment")
    }

    /// The members every MAC command takes.
    private static func macArguments(_ established: OracleEstablished, from sender: MacParty, to receiver: MacParty, flow: String)
        -> [JSONObject.Member]
    {
        [
            JSONObject.Member(key: "established", value: .number(JSONNumber(established.handle))),
            JSONObject.Member(key: "method", value: "hkdf-hmac-sha256.v2"),
            JSONObject.Member(key: "sender_user", value: .string(sender.user.rawValue)),
            JSONObject.Member(key: "sender_device", value: .string(sender.device.rawValue)),
            JSONObject.Member(key: "receiver_user", value: .string(receiver.user.rawValue)),
            JSONObject.Member(key: "receiver_device", value: .string(receiver.device.rawValue)),
            JSONObject.Member(key: "flow_id", value: .string(flow)),
        ]
    }

    /// Whether vodozemac accepts `signature` as `key`'s Ed25519 signature of `message`.
    func verifies(_ signature: String, by key: String, over message: [UInt8]) async throws -> Bool {
        try await peer.send("ed25519_verify", ["key": .string(key), "signature": .string(signature), "message": .string(Base64.encode(message))])
            .decode(Bool.self, at: "accepted")
    }

    // MARK: Olm

    /// A new vodozemac Olm account with `oneTimeKeys` one-time keys.
    func newAccount(oneTimeKeys: Int) async throws -> OracleAccount {
        let result = try await peer.send("account_new", ["one_time_keys": .number(JSONNumber(oneTimeKeys))])
        return OracleAccount(
            handle: try result.decode(Int64.self, at: "account"), identityKey: try result.decode(String.self, at: "identity_key"),
            signingKey: try result.decode(String.self, at: "ed25519_key"), oneTimeKeys: try result.decode([String].self, at: "one_time_keys"))
    }

    /// `account`'s Ed25519 signature of `message`, unpadded Base64.
    func sign(_ account: OracleAccount, _ message: [UInt8]) async throws -> String {
        try await peer.send("account_sign", ["account": .number(JSONNumber(account.handle)), "message": .string(Base64.encode(message))])
            .decode(String.self, at: "signature")
    }

    /// An outbound Olm session of `account` with the device of `identityKey`, on its one-time key `oneTimeKey`.
    func outboundSession(_ account: OracleAccount, identityKey: String, oneTimeKey: String) async throws -> Int64 {
        let result = try await peer.send(
            "session_outbound",
            ["account": .number(JSONNumber(account.handle)), "identity_key": .string(identityKey), "one_time_key": .string(oneTimeKey)])
        guard try result.decode(Bool.self, at: "accepted") else {
            throw OracleRefusal.refused("session_outbound")
        }
        return try result.decode(Int64.self, at: "session")
    }

    /// `plaintext` encrypted in `session`: the message type and body.
    func encrypt(_ session: Int64, _ plaintext: [UInt8]) async throws -> OlmWireMessage {
        let result = try await peer.send("session_encrypt", ["session": .number(JSONNumber(session)), "plaintext": .string(Base64.encode(plaintext))])
        return OlmWireMessage(type: try result.decode(Int64.self, at: "type"), body: try result.decode(String.self, at: "body"))
    }

    /// The plaintext of the pre-key message `body` from the device of `identityKey`, on a new inbound session of
    /// `account`.
    func decryptPreKey(_ account: OracleAccount, identityKey: String, body: String) async throws -> [UInt8] {
        let result = try await peer.send(
            "session_inbound", ["account": .number(JSONNumber(account.handle)), "identity_key": .string(identityKey), "body": .string(body)])
        guard try result.decode(Bool.self, at: "accepted") else {
            throw OracleRefusal.refused("session_inbound")
        }
        return try Base64.decode(try result.decode(String.self, at: "plaintext"))
    }
}

/// Launches the process-wide oracle once and hands it to every caller.
private actor SharedSasOracle {
    /// The process's launcher.
    static let instance = SharedSasOracle()

    /// The launch, running or finished.
    private var launch: Task<Result<SasOracle, any Error>, Never>?

    /// The oracle, launched now when there is none yet.
    func oracle() async throws -> SasOracle {
        let started: Task<Result<SasOracle, any Error>, Never>
        if let launch {
            started = launch
        } else {
            started = Task { () async -> Result<SasOracle, any Error> in
                do {
                    return .success(try await SasOracle.launch())
                } catch {
                    return .failure(error)
                }
            }
            launch = started
        }
        return try await started.value.get()
    }
}

/// A vodozemac SAS of the oracle.
struct OracleSas: Sendable {
    /// Its handle.
    let handle: Int64
    /// Its ephemeral public key.
    let publicKey: String
}

/// An established SAS of the oracle.
struct OracleEstablished: Sendable {
    /// Its handle.
    let handle: Int64
}

/// A vodozemac Olm account of the oracle.
struct OracleAccount: Sendable {
    /// Its handle.
    let handle: Int64
    /// Its Curve25519 identity key.
    let identityKey: String
    /// Its Ed25519 signing key.
    let signingKey: String
    /// Its unpublished one-time keys.
    let oneTimeKeys: [String]
}

/// One side of a SAS as the code derivation names it: user, device and ephemeral key.
struct SasParty: Sendable {
    /// The user.
    let user: UserId
    /// The device.
    let device: DeviceId
    /// The ephemeral public key.
    let key: String

    /// The oracle's form.
    var json: JSONValue {
        ["user": .string(user.rawValue), "device": .string(device.rawValue), "key": .string(key)]
    }
}

/// One side of a MAC: user and device.
struct MacParty: Sendable {
    /// The user.
    let user: UserId
    /// The device.
    let device: DeviceId
}

/// What a MAC covers.
enum MacInput: Sendable {
    /// One key, by key ID and key text.
    case key(id: String, key: String)
    /// The key-ID list.
    case keyIds([String])
}

/// The short codes, as emoji table indices and numbers.
struct SasCodes: Sendable, Equatable {
    /// The seven emoji indices.
    let emoji: [Int]
    /// The three numbers.
    let decimals: [Int]
}

/// An Olm message on the wire.
struct OlmWireMessage: Sendable {
    /// 0 for a pre-key message, 1 for a normal one.
    let type: Int64
    /// The Base64 body.
    let body: String
}

/// The oracle refused an operation.
enum OracleRefusal: Error {
    /// vodozemac refused this command.
    case refused(String)
}
