import FabricCore
import FabricE2EE
import FabricJSON
import FabricTestHarness
import FabricWork
import Foundation
import Testing

/// `enableBackup` when the user has not entered the default key (EI 1.27: the new backup key is written under the
/// default key only when the user entered it; the security pane's checkbox starts it so whenever the pane holds no key,
/// as after a relaunch).
extension IdentityOperationTests {
    /// Fabric set up recovery, and backup is then turned on without the recovery key: the operation succeeds, a
    /// version signed by the master key is created and adopted, `m.key_backup` says enabled, and the backup key stays
    /// on this device only, which the checker reports as the one problem and Fabric's verdict as
    /// `backupKeyMissingFromSecretStorage`, whose repair stores it once the user enters the key.
    @Test
    func enableBackupWithoutTheDefaultKeyTurnsBackupOnAndLeavesTheKeyToBeStored() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()

            // Act
            let run = try await scenario.device.perform(try PreparedIdentityOperation.enableBackup(defaultKey: nil))
            let outcome = try await scenario.settled(run)
            let report = try await scenario.checker.check(keys: [identity.keyBase64])
            let flag = try await scenario.accountData("m.key_backup")
            let verdict = try await scenario.verdict()

            // Assert
            #expect(outcome == .succeeded || outcome == .removed, "\(outcome)")
            #expect(scenario.device.jobs.recorded.contains { if case .adopted = $0 { true } else { false } })
            #expect(report.backup?.signedByMaster == true)
            #expect(report.problems == ["m.megolm_backup.v1 has no copy under the default key"])
            #expect(flag?["enabled"] == .bool(true))
            #expect(verdict == .backupKeyMissingFromSecretStorage)
        }
    }
}
