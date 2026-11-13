import FabricCore
import FabricE2EE
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The default key the security pane keeps after an action that made it, through the app as it ships (PLAN W15.2; trace
/// row CAP-backup-and-recovery; EI 1.26 to 1.28; ES 1.8.11): setting up recovery (with a random key or a passphrase),
/// changing the recovery key and resetting the identity each make a new default key, and a backup action right after
/// writes the new backup key under that key without asking for it again. EI's independent checker then opens the backup
/// key in secret storage with only what the user was shown or chose, so a backup the pane left without its key, or under
/// a key that is no longer the default, fails here.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RecoveryKeyKeptCapabilityTests {
    /// Alice sets up recovery with a random key and turns on Back up message keys while sync has not brought the new
    /// default key back (every `/sync` answer comes without account data): the backup still stores its key under the new
    /// default key, which the checker opens with the recovery key the pane showed.
    @Test(arguments: HomeserverKind.allCases) func backupTurnedOnBeforeSyncBringsTheNewRecoveryKeyBackIsStoredUnderIt(on server: HomeserverKind) async throws {
        try await SecurityPeers.run(on: server) { scenario, _ in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle(identity: "This Mac verified by its own identity") { $0 == .verified }
            let withheld = try await Self.withholdSyncedAccountData(on: app)

            // Act
            let made = try await app.perform(.setUpRecovery(.randomKey))
            let syncedDefault = try await app.syncedDefaultKey()
            let enabled = try await app.perform(.enableBackup)
            try await app.listener.removeRule(withheld)
            guard case .completed(.recoveryKeyCreated(let shown?)) = made else {
                Issue.record("setting up recovery ended \(made)")
                return
            }
            let key = try #require(RecoveryKeyBytes.base64(of: shown.revealForRecovery()))
            let backup = try await scenario.server.backupVersion(as: alice)
            let verdict = try await SecretStorageChecker.with(alice, on: scenario.server) { checker in try await checker.check(key: key) }

            // Assert
            #expect(syncedDefault == .none)
            #expect(enabled.succeeded, "\(enabled)")
            #expect(backup != nil)
            #expect(verdict.problems == [])
            #expect(verdict.secretsMatching["m.megolm_backup.v1"] == true)
            #expect(verdict.backupSignedByMaster == true)
        }
    }

    /// Alice sets up recovery with a passphrase and turns on Back up message keys, sync still without the new default
    /// key: the backup stores its key under the key the passphrase derives, which the checker derives from the
    /// passphrase alone by the default key's description (the pane kept the derived key, never needing the passphrase or
    /// the synced description again).
    @Test(arguments: HomeserverKind.allCases) func backupTurnedOnAfterRecoveryWithAPassphraseIsStoredUnderThePassphrasesKey(on server: HomeserverKind) async throws {
        try await SecurityPeers.run(on: server) { scenario, _ in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle(identity: "This Mac verified by its own identity") { $0 == .verified }
            let passphrase = "plenty of words make a passphrase"
            let withheld = try await Self.withholdSyncedAccountData(on: app)

            // Act
            let made = try await app.perform(.setUpRecovery(.passphrase(Passphrase(passphrase))))
            let syncedDefault = try await app.syncedDefaultKey()
            let enabled = try await app.perform(.enableBackup)
            try await app.listener.removeRule(withheld)
            let verdict = try await SecretStorageChecker.with(alice, on: scenario.server) { checker in try await checker.check(passphrase: passphrase) }

            // Assert
            #expect(made.succeeded, "\(made)")
            #expect(syncedDefault == .none)
            #expect(enabled.succeeded, "\(enabled)")
            #expect(verdict.problems == [])
            #expect(verdict.secretsMatching["m.megolm_backup.v1"] == true)
            #expect(verdict.secretsMatching["m.cross_signing.master"] == true)
        }
    }

    /// Alice sets up recovery, changes the recovery key and then turns on Back up message keys: the backup stores its
    /// key under the new recovery key, not the one set up first, and the checker opens everything with the new key alone.
    @Test(arguments: HomeserverKind.allCases) func backupTurnedOnAfterChangingTheRecoveryKeyIsStoredUnderTheNewKey(on server: HomeserverKind) async throws {
        try await SecurityPeers.run(on: server) { scenario, _ in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle(identity: "This Mac verified by its own identity") { $0 == .verified }
            let first = try await app.perform(.setUpRecovery(.randomKey))

            // Act
            let changed = try await app.perform(.changeRecoveryKey(.randomKey))
            let enabled = try await app.perform(.enableBackup)
            guard case .completed(.recoveryKeyCreated(let shown?)) = changed else {
                Issue.record("changing the recovery key ended \(changed)")
                return
            }
            let key = try #require(RecoveryKeyBytes.base64(of: shown.revealForRecovery()))
            let verdict = try await SecretStorageChecker.with(alice, on: scenario.server) { checker in try await checker.check(key: key) }

            // Assert
            #expect(first.succeeded, "\(first)")
            #expect(enabled.succeeded, "\(enabled)")
            #expect(verdict.problems == [])
            #expect(verdict.secretsMatching["m.megolm_backup.v1"] == true)
        }
    }

    /// Alice, in an encrypted room with Bob, has recovery and a backup, then resets her identity (answering the password
    /// stage), which shows a new recovery key; she then resets the key backup without typing a key, as the Reset Key
    /// Backup sheet lets her, the old backup restored first: the new backup version's key is stored under the reset's new
    /// key, which the checker opens with the key the reset showed, and the version is signed by the new master key.
    @Test(arguments: HomeserverKind.allCases) func backupResetAfterResettingTheIdentityIsStoredUnderTheResetsRecoveryKey(on server: HomeserverKind) async throws {
        try await SecurityPeers.run(on: server) { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", encryption: .encrypted, members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle(identity: "This Mac verified by its own identity") { $0 == .verified }
            try await app.open(room)
            let first = try await app.perform(.setUpRecovery(.randomKey))
            let enabled = try await app.perform(.enableBackup)
            let before = try await scenario.server.backupVersion(as: alice)

            // Act
            let reset = try await app.perform(.resetIdentity, password: alice.password)
            let resetBackup = try await app.perform(.resetBackup(nil))
            guard case .completed(.recoveryKeyCreated(let shown?)) = reset else {
                Issue.record("resetting the identity ended \(reset)")
                return
            }
            let key = try #require(RecoveryKeyBytes.base64(of: shown.revealForRecovery()))
            let after = try await scenario.server.backupVersion(as: alice)
            let verdict = try await SecretStorageChecker.with(alice, on: scenario.server) { checker in try await checker.check(key: key) }

            // Assert
            #expect(first.succeeded, "\(first)")
            #expect(enabled.succeeded, "\(enabled)")
            #expect(resetBackup.succeeded, "\(resetBackup)")
            #expect(before != nil)
            #expect(after != nil)
            #expect(after?.version != before?.version)
            #expect(verdict.problems == [])
            #expect(verdict.secretsMatching["m.megolm_backup.v1"] == true)
            #expect(verdict.secretsMatching["m.cross_signing.master"] == true)
            #expect(verdict.backupSignedByMaster == true)
        }
    }

    /// Strips account data from every `/sync` answer the app gets until the rule is removed: the app's synced secret
    /// storage then stays as it was, while the server's changes as the actions make them.
    private static func withholdSyncedAccountData(on app: CapabilityApp) async throws -> ProxyRuleID {
        try await app.listener.addRule(ProxyMatch(method: .get, path: "/sync$"), .rewrite([.delete(path: "account_data")]))
    }
}
