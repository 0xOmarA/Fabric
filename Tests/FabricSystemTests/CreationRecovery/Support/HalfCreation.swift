import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// Sign-ins through an app host's `signIn` line (the production `SignInSurface.model`, EI 1.9) killed at a crash point
/// of account creation, and what the next launch's creation recovery made of them: the registry row, the sealing-key
/// item and the store files, read by counterparts that share no code with Fabric (the system's `sqlite3`, the host
/// keychain's JSON file, the file system).
struct HalfCreation {
    /// The scenario.
    let scenario: SystemScenario

    /// Registers a user with `prefix` and starts its sign-in in a host whose `point` is armed to terminate; returns the
    /// user and the account key of the row the killed creation left `creating`.
    func killed(at point: String, prefix: String) async throws -> KilledCreation {
        let user = try await scenario.instance.registerUser(prefix: prefix)
        let host = try await scenario.launch(.app, crashPoints: [try Self.rule(point)])
        let signIn = Task { try await host.signIn(user, homeserver: scenario.homeserver) }
        guard try await host.waitForCrashPoint(timeout: .seconds(90)) else {
            signIn.cancel()
            throw HarnessFailure.timedOut(what: "the sign-in to reach \(point)")
        }
        _ = await signIn.result
        let creating = try registryRows().filter { $0.stage == Self.creatingStage }
        guard creating.count == 1, let row = creating.first else {
            throw HarnessFailure.malformed(what: "the killed creation's registry row", reason: "\(creating)")
        }
        return KilledCreation(user: user, account: row.account)
    }

    /// Every registry row as the system's `sqlite3` reads it.
    func registryRows() throws -> [RegistryRowReading] {
        try DatabaseWriteLock.values(of: "SELECT account_key || ' ' || stage FROM account", in: registry).map { line in
            let parts = line.split(separator: " ").map(String.init)
            guard parts.count == 2, let stage = Int64(parts[1]) else {
                throw HarnessFailure.malformed(what: "a registry row", reason: line)
            }
            return RegistryRowReading(account: try AccountKey(parts[0]), stage: stage)
        }
    }

    /// The row of `account`, `nil` when the registry has none.
    func row(of account: AccountKey) throws -> RegistryRowReading? {
        try registryRows().first { $0.account == account }
    }

    /// Whether the host keychain holds an item for `account`.
    func hasItem(_ account: AccountKey) throws -> Bool {
        let file = scenario.root.appending(path: "host-keychain.json", directoryHint: .notDirectory)
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
            return false
        }
        let items = try JSONDocument.parse(try Data(contentsOf: file)).root.member("items").elements()
        return try items.contains { try $0.decode(String.self, at: "account") == account.rawValue }
    }

    /// `accounts/<key>/`.
    func directory(of account: AccountKey) -> URL {
        scenario.root.appending(path: "accounts", directoryHint: .isDirectory).appending(path: account.rawValue, directoryHint: .isDirectory)
    }

    /// The entries of `account`'s directory (store files included), empty when it is gone.
    func storeEntries(of account: AccountKey) -> [String] {
        RootFiles.entries(of: directory(of: account))
    }

    /// The digests of `account`'s store files.
    func storeDigests(of account: AccountKey) throws -> [String: [UInt8]] {
        try RootFiles.digests(of: ["store.sqlite", "store.sqlite-wal"], in: directory(of: account))
    }

    /// The registry's `stage` code of a `creating` row (EI 1.5).
    static let creatingStage: Int64 = 1
    /// The registry's `stage` code of an `active` row.
    static let activeStage: Int64 = 2

    /// The root's registry.
    private var registry: URL {
        scenario.root.appending(path: "registry.sqlite", directoryHint: .notDirectory)
    }

    /// The rule that kills a host at `point`.
    private static func rule(_ point: String) throws -> CrashPointRule {
        guard let rule = try CrashPoints.parse(point).first else {
            throw HarnessFailure.malformed(what: "a crash-point rule", reason: point)
        }
        return rule
    }
}

/// A sign-in killed in its creation.
struct KilledCreation: Sendable {
    /// The user at tuwunel.
    let user: TestAccount
    /// The account key of the row it left.
    let account: AccountKey
}

/// One registry row: its key and stage code.
struct RegistryRowReading: Sendable, Equatable, CustomStringConvertible {
    /// The account.
    let account: AccountKey
    /// `account.stage`.
    let stage: Int64

    /// `<key> <stage>`.
    var description: String {
        "\(account.rawValue) \(stage)"
    }
}

/// One resolution of a `creationRecovery` event.
struct RecoveredCreation: Sendable, Hashable {
    /// The account.
    let account: AccountKey
    /// `finished`, `undone`, `leftRunning`, `leftUnreadable`, `notCreating` or `failed`.
    let outcome: String
}

extension SystemHost {
    /// The user's password sign-in through this host's `signIn` line (the production sign-in model); returns the
    /// created account.
    func signIn(_ user: TestAccount, homeserver: URL, timeout: Duration = .seconds(90)) async throws -> AccountKey {
        let result = try await command(
            "signIn",
            ["homeserver": .string(homeserver.absoluteString), "user": .string(user.userID.rawValue), "password": .string(user.password)],
            timeout: timeout)
        return try result.decode(AccountKey.self, at: "account")
    }

    /// The resolutions of the host's launch-time creation recovery, once it ran.
    func creationRecovery(timeout: Duration = .seconds(60)) async throws -> [RecoveredCreation] {
        let event = try await channel.waitForEvent(named: "creationRecovery", timeout: timeout)
        return try event.data.member("resolutions").elements().map { element in
            RecoveredCreation(account: try element.decode(AccountKey.self, at: "account"), outcome: try element.decode(String.self, at: "outcome"))
        }
    }
}
