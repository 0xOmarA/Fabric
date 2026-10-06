import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// One of the identity counterparts of `Tests/Peers/EI/` over JSON lines (EI 4.4): `identity_driver.py`, another
/// device of the user that resets identities and writes configurations, or `checker.py`, the independent
/// consistency checker. Both talk to tuwunel directly with their own access token.
struct IdentityPeer: Sendable {
    /// The JSON-line connection.
    let peer: JSONLinePeer

    /// The scripts.
    enum Script: String {
        /// The other device (level L3).
        case driver = "identity_driver"
        /// The checker (level L3).
        case checker = "checker"
    }

    /// Runs `body` with a started counterpart configured for `account` on `baseURL`, stopping it afterwards.
    static func with<Result: Sendable>(
        _ script: Script, account: TestAccount, baseURL: URL, _ body: (IdentityPeer) async throws -> Result
    ) async throws -> Result {
        let environment = HarnessEnvironment.current
        let directory = try await HarnessPool.shared.allocateDirectory(suite: script.rawValue)
        let path = environment.peersDirectory.appending(path: "EI/\(script.rawValue).py", directoryHint: .notDirectory)
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: script.rawValue, executable: environment.python, arguments: [path.path(percentEncoded: false)],
                environment: ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1"],
                logFile: directory.appending(path: "\(script.rawValue).log", directoryHint: .notDirectory), input: .commands, output: .lines))
        let counterpart = IdentityPeer(peer: JSONLinePeer(process: process))
        do {
            _ = try await counterpart.send(
                "configure",
                [
                    "base_url": .string(baseURL.absoluteString), "user_id": .string(account.userID.rawValue),
                    "access_token": .string(account.accessToken), "password": .string(account.password),
                ])
            let result = try await body(counterpart)
            await counterpart.peer.stop()
            return result
        } catch {
            await counterpart.peer.stop()
            throw error
        }
    }

    /// One command.
    @discardableResult
    func send(_ command: String, _ arguments: JSONValue = .object(JSONObject()), timeout: Duration = .seconds(120)) async throws -> JSONView {
        try await peer.send(command, arguments, timeout: timeout)
    }
}

/// The other device's reset, as `identity_driver.py full_reset` reports it.
struct DriverReset: Sendable {
    /// Its master key, unpadded Base64.
    let master: String
    /// Its secret-storage key ID.
    let keyId: String
    /// Its secret-storage key, unpadded Base64.
    let key: String

    /// Reads the driver's answer.
    init(_ result: JSONView) throws {
        master = try result.member("identity").member("public").decode(String.self, at: "master")
        keyId = try result.member("storage").decode(String.self, at: "key_id")
        key = try result.member("storage").decode(String.self, at: "key")
    }
}

/// The checker's verdict on the account.
struct CheckerReport: Sendable {
    /// Whether the configuration is consistent.
    let consistent: Bool
    /// What is wrong, in the checker's words.
    let problems: [String]
    /// The default key ID the server names.
    let defaultKey: String?
    /// The published master key.
    let master: String?
    /// The published cross-signing keys by usage (`master`, `self_signing`, `user_signing`).
    let published: [String: String]
    /// The key IDs of each secret.
    let keyIds: [String: [String]]
    /// The backup version, its key count and whether the master key signed it.
    let backup: CheckedBackup?

    /// Reads the checker's answer.
    init(_ result: JSONView) throws {
        consistent = try result.member("consistent").bool()
        problems = try result.decode([String].self, at: "problems")
        defaultKey = try result["default_key"].flatMap { $0.isNull ? nil : try $0.string() }
        master = try result.member("published")["master"].flatMap { $0.isNull ? nil : try $0.string() }
        var keys: [String: String] = [:]
        for member in try result.member("published").members() where !member.value.isNull {
            keys[member.key.rawValue] = try member.value.string()
        }
        published = keys
        var ids: [String: [String]] = [:]
        for member in try result.member("secrets").members() {
            ids[member.key.rawValue] = try member.value.decode([String].self, at: "key_ids")
        }
        keyIds = ids
        backup = try result["backup"].flatMap { view in
            view.isNull
                ? nil
                : CheckedBackup(
                    version: try view.decode(String.self, at: "version"), count: try view.decode(Int64.self, at: "count"),
                    signedByMaster: try view.member("signed_by_master").bool())
        }
    }
}

/// The backup as the checker saw it.
struct CheckedBackup: Sendable, Equatable {
    /// The version.
    let version: String
    /// The keys it holds.
    let count: Int64
    /// Whether the published master key signed its auth data.
    let signedByMaster: Bool
}

/// The checker's convenience commands.
extension IdentityPeer {
    /// The checker's report given the secret-storage keys the test knows (unpadded Base64).
    func check(keys: [String]) async throws -> CheckerReport {
        try CheckerReport(try await send("check", ["keys": .array(keys.map { .string($0) })]))
    }

    /// The entries `key` opens, as `name key_id public` strings.
    func opened(by key: String) async throws -> [OpenedEntry] {
        try await send("decrypt_with", ["key": .string(key)]).member("opened").elements().map { view in
            OpenedEntry(
                name: try view.decode(String.self, at: "name"), keyId: try view.decode(String.self, at: "key_id"),
                publicKey: try view["public"].flatMap { $0.isNull ? nil : try $0.string() })
        }
    }
}

/// One entry a key opened.
struct OpenedEntry: Sendable, Equatable {
    /// The secret.
    let name: String
    /// The key ID it is filed under.
    let keyId: String
    /// The public key its plaintext derives.
    let publicKey: String?
}
