import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// EI's independent consistency checker (`Tests/Peers/EI/checker.py`, EI 4.1 level L3) over JSON lines: it reads the
/// user's identity, secret storage and backup from tuwunel with its own token and judges them from the spec text, so
/// the system tests' verdicts never come from Fabric.
struct IdentityChecker: Sendable {
    /// The JSON-line connection.
    let peer: JSONLinePeer

    /// Runs `body` with a checker configured for `user` on `scenario`'s server, stopping it afterwards.
    static func with<Result: Sendable>(_ user: TestAccount, in scenario: SystemScenario, _ body: (IdentityChecker) async throws -> Result) async throws -> Result {
        let environment = HarnessEnvironment.current
        let directory = try await HarnessPool.shared.allocateDirectory(suite: "identity-checker")
        let script = environment.peersDirectory.appending(path: "EI/checker.py", directoryHint: .notDirectory)
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "identity-checker", executable: environment.python, arguments: [script.path(percentEncoded: false)],
                environment: ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1", "TMPDIR": directory.path(percentEncoded: false)],
                logFile: directory.appending(path: "identity-checker.log", directoryHint: .notDirectory), input: .commands, output: .lines))
        let checker = IdentityChecker(peer: JSONLinePeer(process: process))
        do {
            _ = try await checker.peer.send(
                "configure",
                [
                    "base_url": .string(scenario.instance.baseURL.absoluteString), "user_id": .string(user.userID.rawValue),
                    "access_token": .string(user.accessToken), "password": .string(user.password),
                ])
            let result = try await body(checker)
            await checker.peer.stop()
            return result
        } catch {
            await checker.peer.stop()
            throw error
        }
    }

    /// The checker's verdict given the secret-storage keys `keys` (unpadded Base64 of the raw keys): whether the
    /// configuration is consistent, and the backup version it saw.
    func check(keys: [String]) async throws -> IdentityVerdict {
        let result = try await peer.send("check", ["keys": .array(keys.map { .string($0) })], timeout: .seconds(120))
        return IdentityVerdict(
            consistent: (try? result.decode(Bool.self, at: "consistent")) ?? false,
            backupVersion: try? result.member("backup").decode(String.self, at: "version"),
            problems: (try? result.decode([String].self, at: "problems")) ?? [])
    }

    /// The public keys derived from every secret entry that `key` opens, by secret name.
    func opened(with key: String) async throws -> [String: String] {
        let result = try await peer.send("decrypt_with", ["key": .string(key)], timeout: .seconds(120))
        var opened: [String: String] = [:]
        for entry in try result.member("opened").elements() {
            if let name = try? entry.decode(String.self, at: "name"), let derived = try? entry.decode(String.self, at: "public") {
                opened[name] = derived
            }
        }
        return opened
    }
}

/// The checker's verdict.
struct IdentityVerdict: Sendable, Equatable {
    /// Every rule held.
    let consistent: Bool
    /// The backup version, when one exists.
    let backupVersion: String?
    /// What did not hold.
    let problems: [String]
}

/// The identity operations of EI 1.28 driven through a host (the `identity` control line), answering the operation's
/// result: the new recovery key, when it makes one.
extension SystemHost {
    /// Starts identity operation `operation` (`resetIdentity`, `enableBackup`, `resetBackup`, `setupRecovery`) for
    /// `account` with the user's password for interactive authentication; returns the answer.
    @discardableResult
    func identity(_ operation: String, account: SystemAccount, arguments: [JSONObject.Member] = [], timeout: Duration = .seconds(120)) async throws -> JSONView {
        try await command(
            "identity",
            .object(
                JSONObject(
                    members: [
                        JSONObject.Member(key: "account", value: .string(account.key.rawValue)), JSONObject.Member(key: "operation", value: .string(operation)),
                        JSONObject.Member(key: "password", value: .string(account.user.password)),
                    ] + arguments)), timeout: timeout)
    }
}

/// The server's backup versions as tuwunel lists them.
enum BackupVersions {
    /// The current version, `nil` when none exists.
    static func current(of user: TestAccount, in scenario: SystemScenario) async throws -> String? {
        let response = try await scenario.instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/room_keys/version"), as: user)
        guard response.status == 200 else {
            return nil
        }
        return try response.document().root.decode(String.self, at: "version")
    }
}
