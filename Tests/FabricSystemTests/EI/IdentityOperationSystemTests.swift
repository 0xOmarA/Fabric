import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// EI's identity operations and key backup across processes (EI 1.27, 1.28; C67, C71, C73, backup row 7): the system
/// variants of W8.2's integration tests, with W8.3's real backup jobs, judged by EI's independent checker and the
/// server's backup endpoints. The operations are started through the host's `identity` control line, which answers
/// the operation's outcome and, for operations that make one, the new secret-storage key (`key`, unpadded Base64).
@Suite(.serialized, .scratchDirectory)
struct IdentityOperationSystemTests {
    /// EI 1.12's `crossSigningReady` item on a fresh account, owned by either role: nobody starts an identity
    /// operation, yet the owner bootstraps cross-signing silently once its own `/keys/query` finds no master key; the
    /// server then lists a master key and this device signed by the published self-signing key, and the owner's
    /// checklist records the item done.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)), arguments: BootstrapOwner.allCases)
    func freshAccountBootstrapsCrossSigningWithoutTheUser(owner: BootstrapOwner) async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let host = try await scenario.launch(owner.role)
            let account = try await scenario.signedIn("silent", through: host)

            // Act
            let after = try await scenario.waitForCrossSigning(of: account, through: host)
            let item = try await host.checklistState(of: "crossSigningReady", account: account.key)

            // Assert
            #expect(after.master != nil)
            #expect(after.deviceSigned)
            #expect(item == "done")
        }
    }

    /// C67: `resetIdentity` in an app host killed at a crash point; a fresh app host resumes the journal from the store,
    /// and the checker judges the end with the key that should be the default. At `e2ee.afterIdentityStep(k)` of each
    /// of the 13 steps (an account with recovery and a backup) the reset converges under its new key: published keys,
    /// secrets under the new default key only, the backup key moved there and the backup signed by the new master.
    /// Step 13's commit ends the journal, so no kill happens there. At `e2ee.afterCompensationStep(k)` of each of the
    /// three compensation steps (another device resets while the answer of our step 9 is held, so step 10 finds its
    /// master published) the reset ends `concurrentReset` and the other device's identity stands: its key is the
    /// default and opens every cross-signing secret, and no secret keeps an entry under our key.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)), arguments: ResetKillPoint.all)
    func identityResetConvergesAfterKillAtEveryStep(point: ResetKillPoint) async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("reset", through: app)
            try await point.prepare(account, through: app, in: scenario)
            try await app.quit()
            let doomed = try await scenario.launch(.app, crashPoints: [point.rule])
            try await doomed.waitForOwning(account.key)

            // Act
            let run = try await point.run(doomed, account: account, in: scenario)

            // Assert
            #expect(run.killed == point.isReachable)
            #expect(run.outcome == point.expectedOutcome)
            #expect(run.verdict.problems.filter { !$0.contains("has copies under other keys") } == [])
            #expect(run.verdict.keyIds == point.expectedKeyIds(defaultKey: run.verdict.defaultKey, oldKey: run.oldKey))
            #expect(run.verdict.defaultKey != run.oldKey)
            #expect((run.verdict.backupVersion != nil) == point.hasBackup)
        }
    }

    /// C71: `resetBackup` while the new version's key uploads are held at the proxy: the old backup key stays in secret
    /// storage (`m.megolm_backup.v1` under the default key still derives the old version's public key) until the new
    /// version holds every key; once the uploads go through, the secret holds the new version's key and the checker
    /// finds the configuration consistent.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)))
    func resetBackupKeepsOldKeyInSecretStorageUntilNewVersionHoldsEveryKey() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("rebackup", through: app)
            let recovery = try await app.setUpRecovery(account, in: scenario)
            try await app.succeededIdentity("enableBackup", account: account)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
            for index in 0..<5 {
                _ = try await bob.peer.send("ext_ei_rotate", ["room": .string(room.rawValue)])
                try await bob.sendText(BurstText.text("backed-c71", index), to: room)
            }
            let oldPublic = try await BackupVersions.publicKey(of: account.user, in: scenario)
            let held = try await scenario.proxy.addRule(ProxyMatch(method: .put, path: "^/_matrix/client/v3/room_keys/keys"), .hold(name: "c71", until: .release))

            // Act
            async let reset = app.identity("resetBackup", account: account, timeout: .seconds(240))
            try await eventually("the new version's uploads are held", timeout: .seconds(120), interval: .milliseconds(200)) {
                !(try await scenario.proxy.pending().holds.isEmpty)
            }
            let during = try await IdentityChecker.with(account.user, in: scenario) { checker in try await checker.opened(with: recovery) }
            try await scenario.proxy.removeRule(held)
            _ = try await scenario.proxy.release(name: "c71")
            let resetOutcome = try await reset.decode(String.self, at: "outcome")
            let newPublic = try await BackupVersions.publicKey(of: account.user, in: scenario)
            let after = try await IdentityChecker.with(account.user, in: scenario) { checker in
                AfterReset(opened: try await checker.opened(with: recovery), verdict: try await checker.check(keys: [recovery]))
            }

            // Assert
            #expect(resetOutcome == "succeeded")
            #expect(during["m.megolm_backup.v1"] == oldPublic)
            #expect(oldPublic != newPublic)
            #expect(after.opened["m.megolm_backup.v1"] == newPublic)
            #expect(after.verdict.consistent, "\(after.verdict.problems)")
        }
    }

    /// C73: two devices of the user (two accounts of one root) enable the backup at the same moment: the server ends with
    /// exactly one backup version, and both devices use it: each operation ends `succeeded` (the loser adopted the
    /// winner's version instead of failing after deleting its own) and each store holds that one version.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)))
    func simultaneousBackupEnableYieldsOneVersion() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let first = try await scenario.signedIn("twodevices", through: app)
            try await app.setUpRecovery(first, in: scenario)
            let session = try await SecondSession.login(first.user, in: scenario)
            let second = try await scenario.provision(session.account, through: app)

            // Act
            async let enableFirst = app.identity("enableBackup", account: first)
            async let enableSecond = app.identity("enableBackup", account: second)
            let answers = [try await enableFirst, try await enableSecond]
            let versions = try await BackupVersions.all(of: first.user, in: scenario)
            let outcomes = try answers.map { try $0.decode(String.self, at: "outcome") }
            let stored = answers.map { try? $0.decode(String.self, at: "version") }
            let reasons = answers.map { (try? $0.decode(String.self, at: "reason")) ?? "none" }

            // Assert
            #expect(versions.count == 1)
            #expect(outcomes == ["succeeded", "succeeded"], "reasons \(reasons)")
            #expect(stored == [versions.first, versions.first])
        }
    }

    /// C73: the backup holds five keys no Fabric device has: another device of the user (a second session that runs no
    /// Fabric code) uploaded vodozemac sessions into the current version, and the app's own store lists none of them.
    /// `resetBackup` either restores them first (the new version then holds each of them, and at least every key the
    /// old one held) or asks for consent naming how many keys would be lost (the server's count) and replaces nothing.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)))
    func resetWithServerOnlyKeysRestoresFirstOrNamesCount() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("serveronly", through: app)
            try await app.setUpRecovery(account, in: scenario)
            try await app.succeededIdentity("enableBackup", account: account)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
            let other = try await SecondSession.login(account.user, in: scenario)
            let serverOnly = try await ServerOnlyKeys.upload(5, in: room, of: account.user, as: other.account, scenario: scenario)
            let local = Set(try await app.probe("megolmSessions", account: account.key).member("sessions").elements().map { try $0.decode(String.self, at: "session") })
            let oldVersion = try await BackupVersions.current(of: account.user, in: scenario)
            let before = try await BackupVersions.keyCount(of: account.user, in: scenario)

            // Act
            let answer = try await app.identity("resetBackup", account: account, timeout: .seconds(240))
            let outcome = try answer.decode(String.self, at: "outcome")
            let named = try? answer.decode(Int64.self, at: "serverOnlyKeys")
            let newVersion = try await BackupVersions.current(of: account.user, in: scenario)
            let after = try await BackupVersions.keyCount(of: account.user, in: scenario)
            let backed = try await BackupVersions.sessions(of: account.user, in: room, scenario: scenario)
            let restoredFirst = outcome == "succeeded" && newVersion != oldVersion && serverOnly.isSubset(of: backed) && after >= before
            let namedCount = outcome == "consentRequired" && named == before && newVersion == oldVersion && after == before

            // Assert
            #expect(serverOnly.count == 5)
            #expect(local.isDisjoint(with: serverOnly))
            #expect(before >= 5)
            #expect(restoredFirst || namedCount, "outcome \(outcome), named \(String(describing: named)), versions \(String(describing: oldVersion)) to \(String(describing: newVersion)), \(before) to \(after) keys")
        }
    }

    /// Backup row 7: with the backup enabled, nio sends 100 encrypted messages (a new Megolm session every ten), the
    /// first 50 while the app owns and the last 50 while only the agent runs: every one of their inbound sessions
    /// reaches the server's backup (weaker oracle: the backup's session list at tuwunel, not a vodozemac decryption of
    /// each session).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(8)))
    func allSessionsReachBackupIncludingAgentOnly() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("backupall", through: app)
            try await app.setUpRecovery(account, in: scenario)
            try await app.succeededIdentity("enableBackup", account: account)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)

            // Act
            var events: [EventId] = []
            for index in 0..<100 {
                if index == 50 {
                    try await app.quit()
                    try await agent.waitForOwning(account.key)
                }
                if index.isMultiple(of: 10) {
                    _ = try await bob.peer.send("ext_ei_rotate", ["room": .string(room.rawValue)])
                }
                events.append(try await bob.sendText(BurstText.text("backup-row7", index), to: room))
            }
            try await scenario.waitForDecrypted(events, account: account, through: agent, timeout: .seconds(180))
            let local = Set(try await agent.probe("megolmSessions", account: account.key).member("sessions").elements().map { try $0.decode(String.self, at: "session") })
            let backed = try await eventuallyFinds("every session reaches the backup", timeout: .seconds(180), interval: .seconds(1)) {
                () async throws -> Set<String>? in
                let sessions = try await BackupVersions.sessions(of: account.user, in: room, scenario: scenario)
                return local.isSubset(of: sessions) ? sessions : nil
            }

            // Assert
            #expect(local.count >= 10)
            #expect(local.isSubset(of: backed))
        }
    }
}

/// The role that owns the account whose cross-signing is bootstrapped.
enum BootstrapOwner: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The app.
    case app
    /// The agent.
    case agent

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The host role.
    var role: HostRoleArgument {
        switch self {
        case .app: .app
        case .agent: .agent
        }
    }
}

/// What the checker saw after `resetBackup`.
struct AfterReset: Sendable {
    /// The secrets the recovery key opens.
    let opened: [String: String]
    /// The verdict.
    let verdict: IdentityVerdict
}

extension BackupVersions {
    /// The current version's public key (`auth_data.public_key`).
    static func publicKey(of user: TestAccount, in scenario: SystemScenario) async throws -> String {
        try await scenario.instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/room_keys/version"), as: user)
            .requiring(status: 200..<300, path: "room_keys/version").document().root.member("auth_data").decode(String.self, at: "public_key")
    }

    /// Every version the server holds for `user`, probing every number up to the current version's: tuwunel numbers
    /// versions from one counter shared with its other records, so a user's versions are neither 1, 2, … nor
    /// consecutive, and none is above the current (newest) one.
    static func all(of user: TestAccount, in scenario: SystemScenario) async throws -> [String] {
        guard let current = try await current(of: user, in: scenario), let newest = Int(current) else {
            return []
        }
        var versions: [String] = []
        for number in 1...newest {
            let response = try await scenario.instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/room_keys/version/\(number)"), as: user)
            if response.status == 200 {
                versions.append(String(number))
            }
        }
        return versions
    }

    /// The current version's key count.
    static func keyCount(of user: TestAccount, in scenario: SystemScenario) async throws -> Int64 {
        try await scenario.instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/room_keys/version"), as: user)
            .requiring(status: 200..<300, path: "room_keys/version").document().root.decode(Int64.self, at: "count")
    }

    /// The session IDs the current version holds for `room`.
    static func sessions(of user: TestAccount, in room: RoomId, scenario: SystemScenario) async throws -> Set<String> {
        guard let version = try await current(of: user, in: scenario) else {
            return []
        }
        let response = try await scenario.instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/room_keys/keys/\(room.rawValue)", query: ["version": version]), as: user)
        guard response.status == 200 else {
            return []
        }
        return Set(try response.document().root.member("sessions").members().map(\.key.rawValue))
    }
}
