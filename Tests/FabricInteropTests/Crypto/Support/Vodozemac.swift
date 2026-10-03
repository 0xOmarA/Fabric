import FabricCore
import FabricCrypto
import FabricJSON
import FabricTestHarness
import Foundation

/// The vodozemac oracle (`Tests/Peers/EI/vodo_oracle.py`, EI 4.1 level L2): vodozemac 0.10 objects driven
/// over JSON lines, so every Fabric decision can be compared with vodozemac's for the same bytes.
///
/// ```swift
/// let vodozemac = try await Vodozemac.start()
/// defer { Task { await vodozemac.stop() } }
/// let account = try await vodozemac.newAccount(oneTimeKeys: 1)
/// ```
struct Vodozemac: Sendable {
    /// The JSON-line connection.
    let peer: JSONLinePeer

    /// Starts the oracle process under the run folder of the harness.
    static func start() async throws -> Vodozemac {
        let environment = HarnessEnvironment.current
        let directory = try await HarnessPool.shared.allocateDirectory(suite: "vodo-oracle")
        let script = environment.peersDirectory.appending(path: "EI/vodo_oracle.py", directoryHint: .notDirectory)
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "vodo-oracle", executable: environment.python, arguments: [script.path(percentEncoded: false)],
                environment: ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1"],
                logFile: directory.appending(path: "vodo-oracle.log", directoryHint: .notDirectory), input: .commands,
                output: .lines))
        return Vodozemac(peer: JSONLinePeer(process: process))
    }

    /// Runs `body` with a started oracle and stops it afterwards, also when `body` throws.
    static func with<Result: Sendable>(_ body: (Vodozemac) async throws -> Result) async throws -> Result {
        let oracle = try await start()
        do {
            let result = try await body(oracle)
            await oracle.stop()
            return result
        } catch {
            await oracle.stop()
            throw error
        }
    }

    /// Closes the oracle's standard input and waits for it to exit.
    func stop() async {
        await peer.stop()
    }

    /// One command.
    func send(_ command: String, _ arguments: JSONValue) async throws -> JSONView {
        try await peer.send(command, arguments)
    }

    /// The same command for every item, in one round trip.
    func many(_ command: String, _ items: [JSONValue]) async throws -> [JSONView] {
        try await send("many", ["cmd": .string(command), "items": .array(items)]).member("results").elements()
    }

    /// A vodozemac account with `oneTimeKeys` published one-time keys.
    func newAccount(oneTimeKeys: Int) async throws -> OracleAccount {
        let result = try await send("account_new", ["one_time_keys": .number(JSONNumber(oneTimeKeys))])
        return OracleAccount(
            handle: try result.member("account").int64(),
            identityKey: try Curve25519PublicKey(base64: try result.member("identity_key").string()),
            oneTimeKeys: try result.member("one_time_keys").elements().map { try Curve25519PublicKey(base64: try $0.string()) })
    }

    /// A vodozemac account holding exactly Fabric's device secrets and one-time keys: a twin that decides
    /// incoming pre-key messages by vodozemac's rules from Fabric's own keys.
    func twinAccount(of secrets: OlmAccountSecrets, oneTimeKeys: [Curve25519PrivateKey]) async throws -> OracleAccount {
        let result = try await send(
            "account_from_secrets",
            [
                "identity_secret": .string(Base64.encode(secrets.identityKey.secret.revealed)),
                "signing_seed": .string(Base64.encode(secrets.signingKey.seed.revealed)),
                "one_time_secrets": .array(oneTimeKeys.map { .string(Base64.encode($0.secret.revealed)) }),
            ])
        return OracleAccount(
            handle: try result.member("account").int64(),
            identityKey: try Curve25519PublicKey(base64: try result.member("identity_key").string()),
            oneTimeKeys: oneTimeKeys.map(\.publicKey))
    }

    /// An outbound vodozemac session from `account` to a peer's identity and one-time key.
    func outbound(from account: OracleAccount, identity: Curve25519PublicKey, oneTimeKey: Curve25519PublicKey)
        async throws -> OracleVerdict
    {
        try OracleVerdict(
            try await send(
                "session_outbound",
                [
                    "account": .number(JSONNumber(account.handle)), "identity_key": .string(identity.base64),
                    "one_time_key": .string(oneTimeKey.base64),
                ]))
    }

    /// An inbound vodozemac session from a pre-key message; `isolated` works on a copy of the account.
    func inbound(to account: OracleAccount, from identity: Curve25519PublicKey, body: [UInt8], isolation: Isolation)
        async throws -> OracleVerdict
    {
        try OracleVerdict(try await send("session_inbound", Self.inboundArguments(account, identity, body, isolation)))
    }

    /// The arguments of one `session_inbound` call.
    static func inboundArguments(_ account: OracleAccount, _ identity: Curve25519PublicKey, _ body: [UInt8], _ isolation: Isolation)
        -> JSONValue
    {
        [
            "account": .number(JSONNumber(account.handle)), "identity_key": .string(identity.base64),
            "body": .string(Base64.encode(body)), "isolated": .bool(isolation == .copy),
        ]
    }

    /// Encrypts with a vodozemac session.
    func encrypt(_ session: Int64, _ plaintext: [UInt8]) async throws -> OlmCiphertext {
        let result = try await send(
            "session_encrypt", ["session": .number(JSONNumber(session)), "plaintext": .string(Base64.encode(plaintext))])
        let type = try OlmMessageType(wire: Int(try result.member("type").int64()))
        return try OlmCiphertext(type: type, base64: try result.member("body").string())
    }

    /// Decrypts with a vodozemac session; `isolated` works on a copy and leaves the session unchanged.
    func decrypt(_ session: Int64, type: OlmMessageType, body: [UInt8], isolation: Isolation) async throws -> OracleVerdict {
        try OracleVerdict(try await send("session_decrypt", Self.decryptArguments(session, type, body, isolation)))
    }

    /// The arguments of one `session_decrypt` call.
    static func decryptArguments(_ session: Int64, _ type: OlmMessageType, _ body: [UInt8], _ isolation: Isolation) -> JSONValue {
        [
            "session": .number(JSONNumber(session)), "type": .number(JSONNumber(type.wire)),
            "body": .string(Base64.encode(body)), "isolated": .bool(isolation == .copy),
        ]
    }

    /// A vodozemac session holding exactly the given Fabric state.
    func twinSession(of state: OlmSessionState) async throws -> Int64 {
        try await send("session_from_state", ["state": OlmStateJSON.value(of: state)]).member("session").int64()
    }

    /// The state of a vodozemac session in the oracle's state format.
    func state(of session: Int64) async throws -> JSONValue {
        try await send("session_state", ["session": .number(JSONNumber(session))]).member("state").value()
    }

    /// Whether a copy of a vodozemac session is separated from the original.
    enum Isolation: Equatable {
        /// The command works on a copy; the stored object does not change.
        case copy
        /// The command works on the stored object.
        case inPlace
    }
}

/// A vodozemac account in the oracle.
struct OracleAccount: Sendable {
    /// The oracle's handle.
    let handle: Int64
    /// Its Curve25519 identity key.
    let identityKey: Curve25519PublicKey
    /// Its published one-time keys.
    let oneTimeKeys: [Curve25519PublicKey]
}

/// vodozemac's decision on one input: accepted with an optional payload and handle, or refused with the
/// exception it raised.
enum OracleVerdict: Equatable, Sendable {
    /// vodozemac accepted the input.
    case accepted(plaintext: [UInt8]?, handle: Int64?)
    /// vodozemac raised this exception.
    case refused(String)

    /// Reads an oracle result.
    init(_ result: JSONView) throws {
        guard try result.member("accepted").bool() else {
            self = .refused(try result.member("error").string())
            return
        }
        let plaintext = try result[JSONKey("plaintext")].map { try Base64.decode(try $0.string()) }
        let handle = try (result[JSONKey("session")] ?? result[JSONKey("inbound")]).map { try $0.int64() }
        self = .accepted(plaintext: plaintext, handle: handle)
    }

    /// The decision without handles or messages, for comparison with Fabric's.
    var decision: Decision {
        switch self {
        case .accepted(let plaintext, _): .accepted(plaintext ?? [])
        case .refused: .refused
        }
    }

    /// The handle of an accepted session.
    func handle() throws -> Int64 {
        guard case .accepted(_, let handle?) = self else {
            throw OracleError.refused("\(self)")
        }
        return handle
    }
}

/// A decision comparable across implementations.
enum Decision: Equatable, Sendable, CustomStringConvertible {
    /// Accepted, with the payload it produced (empty when there is none).
    case accepted([UInt8])
    /// Refused.
    case refused

    /// A short form for failure messages.
    var description: String {
        switch self {
        case .accepted(let payload): "accepted(\(String(decoding: payload, as: UTF8.self)))"
        case .refused: "refused"
        }
    }

    /// Fabric's decision from a throwing operation that yields a payload.
    static func of(_ operation: () throws -> [UInt8]) -> Decision {
        (try? operation()).map(Decision.accepted) ?? .refused
    }
}

/// Failures of the oracle set-up itself.
enum OracleError: Error {
    /// vodozemac refused a step the scenario needs.
    case refused(String)
}

extension SecretBytes {
    /// The bytes, for building oracle requests and assertions (test targets are outside the reveal rule).
    var revealed: [UInt8] { withSecretBytes { $0 } }
}
