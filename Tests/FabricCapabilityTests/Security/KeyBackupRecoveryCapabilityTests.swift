import FabricCore
import FabricE2EE
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Key backup and recovery through the app as it ships (PLAN W15.2; trace row CAP-backup-and-recovery; EI 1.25 to
/// 1.28): Settings › Privacy & Security sets up recovery and turns the key backup on, tuwunel then holds a secret storage
/// and a backup that EI's independent checker finds consistent with the recovery key the user was shown, and a new Mac
/// that enters that key verifies itself and reads the history the first Mac backed up.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct KeyBackupRecoveryCapabilityTests {
    /// Alice's Mac sets up recovery with a random key, turns on Back up message keys and sends into an encrypted room:
    /// tuwunel holds a backup version signed by her master key with the room's session in it, and the checker, given
    /// only the recovery key the pane showed, opens every secret under the default key to the published keys. Her new
    /// Mac then signs in, enters that key on its encryption card, is verified (tuwunel lists its self-signing
    /// signature), and its timeline shows the message, whose key only the backup holds.
    @Test(arguments: HomeserverKind.allCases) func keyBackupAndRecoveryRestoreHistoryOnANewMac(on server: HomeserverKind) async throws {
        try await SecurityPeers.run(on: server) { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Diary", encryption: .encrypted, members: [alice])
            let first = try await scenario.launchApp()
            _ = try await first.signIn(alice)
            try await first.settle(identity: "the first Mac verified by its own identity") { $0 == .verified }
            try await first.open(room)

            // Act
            let made = try await first.perform(.setUpRecovery(.randomKey))
            guard case .completed(.recoveryKeyCreated(let shown?)) = made else {
                Issue.record("setting up recovery ended \(made)")
                return
            }
            let enabled = try await first.perform(.enableBackup)
            try await first.send("Kept in the backup")
            try await first.settle("the message placed") {
                (try? first.shownMessages().contains { $0.text == "Kept in the backup" }) == true
            }
            let sent = try #require(try first.shownMessages().first { $0.text == "Kept in the backup" }?.event)
            try await first.settle("the room key backed up") { (try? first.securityOverview()?.backup.activity) == .upToDate }
            let backup = try #require(try await scenario.server.backupVersion(as: alice))
            let backedUp = try await scenario.server.backedUpSessions(in: room, version: backup.version, as: alice)
            let key = try #require(RecoveryKeyBytes.base64(of: shown.revealForRecovery()))
            let verdict = try await SecretStorageChecker.with(alice, on: scenario.server) { checker in try await checker.check(key: key) }
            try await first.quit()
            let second = try await scenario.launchApp()
            _ = try await second.signIn(alice)
            try await second.settle(identity: "the new Mac unverified, with recovery set up") {
                if case .thisDeviceUnverified(let options) = $0 { options.recovery == .configured } else { false }
            }
            let entered = try await second.perform(.enterRecovery(.recoveryKey(shown)))
            try await second.settle(identity: "the new Mac verified") { $0 == .verified }
            try await second.open(room)
            try await second.settle("the backed-up message readable on the new Mac") {
                (try? second.shownMessages().contains { $0.event == sent }) == true
            }
            let newMac = try second.device
            let newMacKeys = try await scenario.server.publishedKeys(of: alice.userID, device: newMac, as: alice)

            // Assert
            #expect(enabled.succeeded)
            #expect(backup.algorithm == "m.megolm_backup.v1.curve25519-aes-sha2")
            #expect(backup.count >= 1)
            #expect(!backedUp.isEmpty)
            #expect(verdict.problems == [])
            #expect(verdict.consistent)
            #expect(verdict.backupSignedByMaster == true)
            #expect(verdict.secretsMatching["m.megolm_backup.v1"] == true)
            #expect(verdict.secretsMatching["m.cross_signing.master"] == true)
            #expect(entered == .completed(.recoveryUnlocked))
            #expect(newMacKeys.deviceSignedBySelfSigning)
            let restored = try second.shownMessages().filter { $0.event == sent }
            #expect(restored == [ShownMessage(event: sent, sender: alice.userID, text: "Kept in the backup")])
        }
    }
}
