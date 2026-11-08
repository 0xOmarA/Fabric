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

    /// Runs `body` with a checker configured for `user` on `tenant`'s server, stopping it afterwards.
    static func with<Result: Sendable>(_ user: TestAccount, on tenant: TestTenant, _ body: (IdentityChecker) async throws -> Result) async throws -> Result {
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
                    "base_url": .string(tenant.serverURL.absoluteString), "user_id": .string(user.userID.rawValue),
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
    /// configuration is consistent, the backup version it saw, the default key ID and the key IDs each secret is
    /// filed under.
    func check(keys: [String]) async throws -> IdentityVerdict {
        let result = try await peer.send("check", ["keys": .array(keys.map { .string($0) })])
        var keyIds: [String: Set<String>] = [:]
        for secret in try result.member("secrets").members() {
            keyIds[secret.key.rawValue] = Set(try secret.value.decode([String].self, at: "key_ids"))
        }
        return IdentityVerdict(
            consistent: (try? result.decode(Bool.self, at: "consistent")) ?? false,
            backupVersion: try? result.member("backup").decode(String.self, at: "version"),
            problems: (try? result.decode([String].self, at: "problems")) ?? [], defaultKey: try? result.decode(String.self, at: "default_key"),
            keyIds: keyIds)
    }

    /// The public keys derived from every secret entry that `key` opens, by secret name.
    func opened(with key: String) async throws -> [String: String] {
        let result = try await peer.send("decrypt_with", ["key": .string(key)])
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
    /// `m.secret_storage.default_key`'s key ID, `nil` when there is none.
    let defaultKey: String?
    /// The key IDs each secret's `encrypted` map holds, by secret name (the cross-signing secrets always, the
    /// backup key when a version exists), so a test sees which keys a reset or its compensation left behind.
    let keyIds: [String: Set<String>]
}

/// The identity operations of EI 1.28 driven through a host (the `identity` control line), answering the operation's
/// result: the new recovery key, when it makes one.
extension HostEndpoint {
    /// Starts identity operation `operation` (`resetIdentity`, `enableBackup`, `resetBackup`, `setupRecovery`) for
    /// `account` with the user's password for interactive authentication; returns the answer.
    @discardableResult
    func identity(_ operation: String, account: SystemAccount, arguments: [JSONObject.Member] = []) async throws -> JSONView {
        try await command(
            "identity",
            .object(
                JSONObject(
                    members: [
                        JSONObject.Member(key: "account", value: .string(account.key.rawValue)), JSONObject.Member(key: "operation", value: .string(operation)),
                        JSONObject.Member(key: "password", value: .string(account.user.password)),
                    ] + arguments)))
    }

    /// Starts `operation` as `identity` does and requires it to end `succeeded`, so a setup step that ends otherwise
    /// fails at that step with its outcome and reason instead of leaving every later operation waiting for a key or a
    /// version that was never made.
    @discardableResult
    func succeededIdentity(_ operation: String, account: SystemAccount) async throws -> JSONView {
        let answer = try await identity(operation, account: account)
        let outcome = try answer.decode(String.self, at: "outcome")
        guard outcome == "succeeded" else {
            let reason = (try? answer.decode(String.self, at: "reason")) ?? "none"
            throw HarnessFailure.malformed(what: "the \(operation) answer", reason: "outcome \(outcome), reason \(reason)")
        }
        return answer
    }

    /// Gives a fresh account the secret storage the user's first security sheet makes: once the rig settled, the
    /// owner's silent `bootstrapCrossSigning` (EI 1.12's `crossSigningReady` item) has published the identity and signed
    /// this device at the server (checked, so a bootstrap that did not happen fails here), then runs `setupRecovery`;
    /// returns the recovery key (unpadded Base64).
    @discardableResult
    func setUpRecovery(_ account: SystemAccount, in rig: ProcessRig) async throws -> String {
        try await rig.settle()
        let published = try await PublishedIdentity.of(account, on: rig.tenant)
        let item = try await checklistState(of: "crossSigningReady", account: account.key)
        guard published.master != nil, published.deviceSigned, item == "done" else {
            throw HarnessFailure.malformed(
                what: "the silent bootstrap of \(account.user.userID.rawValue)",
                reason: "master \(published.master ?? "none"), device signed \(published.deviceSigned), item \(item ?? "none")")
        }
        return try await succeededIdentity("setupRecovery", account: account).decode(String.self, at: "key")
    }

    /// The state (`pending`, `done`, `declined`) of EI 1.12's checklist item `item` in `account`'s store, read through
    /// the `deviceBootstrap` probe; `nil` when the store has no such row.
    func checklistState(of item: String, account: AccountKey) async throws -> String? {
        try await probe("deviceBootstrap", account: account).member("items").elements()
            .first { (try? $0.decode(String.self, at: "item")) == item }
            .map { try $0.decode(String.self, at: "state") }
    }
}

/// A user's cross-signing as the server lists it.
enum PublishedIdentity {
    /// `account`'s cross-signing as tuwunel's `/keys/query` lists it: the master key, and whether this device carries a
    /// signature by the published self-signing key. The answer is the server's, so it holds whatever Fabric believes.
    static func of(_ account: SystemAccount, on tenant: TestTenant) async throws -> PublishedCrossSigning {
        let user = account.user
        let userKey = JSONKey(user.userID.rawValue)
        let response = try await tenant.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/keys/query", body: ["device_keys": [userKey: []]]), as: user
        ).requiring(status: 200..<300, path: "keys/query")
        let root = try response.document().root
        let master = try root["master_keys"]?[userKey]?["keys"]?.members().first.map { try $0.value.string() }
        let selfSigning = try root["self_signing_keys"]?[userKey]?["keys"]?.members().first?.key
        let signatures = root["device_keys"]?[userKey]?[JSONKey(user.deviceID.rawValue)]?["signatures"]?[userKey]
        let deviceSigned = selfSigning.map { signatures?[$0] != nil } ?? false
        return PublishedCrossSigning(master: master, deviceSigned: deviceSigned)
    }
}

/// A user's cross-signing as the server publishes it.
struct PublishedCrossSigning: Sendable, Equatable {
    /// The master public key (unpadded Base64), `nil` when none is published.
    let master: String?
    /// Whether the device carries a signature by the published self-signing key.
    let deviceSigned: Bool
}

/// The server's backup versions as tuwunel lists them.
enum BackupVersions {
    /// The current version, `nil` when none exists.
    static func current(of user: TestAccount, on tenant: TestTenant) async throws -> String? {
        let response = try await tenant.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/room_keys/version"), as: user)
        guard response.status == 200 else {
            return nil
        }
        return try response.document().root.decode(String.self, at: "version")
    }
}
