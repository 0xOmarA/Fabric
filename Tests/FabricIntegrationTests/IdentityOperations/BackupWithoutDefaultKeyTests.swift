import FabricAPI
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

    /// Fabric's backup version is deleted by another client that leaves `m.megolm_backup.v1` as it was (older Element's
    /// "Delete backup"), so secret storage still holds the deleted version's key under the default key. Backup is then
    /// turned on without the recovery key: the new version's key cannot be stored, and the old copy opens no version,
    /// so the operation removes it. Secret storage then holds no backup key, the checker reports exactly that, and the
    /// verdict is `backupKeyMissingFromSecretStorage` (whose repair stores this Mac's key once the user enters the
    /// recovery key), never `consistent` over a copy that opens nothing.
    @Test
    func enableBackupWithoutTheDefaultKeyRemovesAnOldBackupKeyThatOpensNoVersion() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let old = try await scenario.enableBackup(identity)
            try await scenario.driver.send("delete_backup", ["version": .string(old.rawValue)])
            let seeded = SecretEntries(content: try await scenario.accountData("m.megolm_backup.v1")).keyIds.map(\.rawValue)

            // Act
            let run = try await scenario.device.perform(try PreparedIdentityOperation.enableBackup(defaultKey: nil))
            let outcome = try await scenario.settled(run)
            let report = try await scenario.checker.check(keys: [identity.keyBase64])
            let verdict = try await scenario.verdict()

            // Assert
            #expect(seeded == [report.defaultKey].compactMap { $0 })
            #expect(outcome == .succeeded || outcome == .removed, "\(outcome)")
            #expect(report.backup?.version != old.rawValue)
            #expect(report.backup?.signedByMaster == true)
            #expect(report.keyIds["m.megolm_backup.v1"] == [])
            #expect(report.problems == ["m.megolm_backup.v1 has no copy under the default key"])
            #expect(verdict == .backupKeyMissingFromSecretStorage)
        }
    }

    /// Backup is turned on without the recovery key, and right after Fabric read `m.megolm_backup.v1` to remove the copies
    /// that open no version, another device writes a key under the default key that opens none either (as a device that
    /// lost late does). Fabric's read-back after its key step finds that copy and removes it, so the operation ends with
    /// secret storage holding no backup key and the verdict `backupKeyMissingFromSecretStorage`, not `consistent`.
    @Test
    func enableBackupWithoutTheDefaultKeyRemovesACopyWrittenAfterItsRead() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let keyId = try #require(try await scenario.checker.check(keys: [identity.keyBase64]).defaultKey)
            let device = scenario.device
            let stray = Data(repeating: 7, count: 32).base64EncodedString().replacingOccurrences(of: "=", with: "")
            device.sender.after(RequestMatch(.getAccountData, targetContains: "m.megolm_backup.v1")) {
                try await scenario.driver.send(
                    "store_secret", ["name": "m.megolm_backup.v1", "key_id": .string(keyId), "key": .string(identity.keyBase64), "secret": .string(stray)])
            }

            // Act
            let run = try await device.perform(try PreparedIdentityOperation.enableBackup(defaultKey: nil))
            let outcome = try await scenario.settled(run)
            let report = try await scenario.checker.check(keys: [identity.keyBase64])
            let verdict = try await scenario.verdict()

            // Assert
            #expect(outcome == .succeeded || outcome == .removed, "\(outcome)")
            #expect(device.sender.requests.filter { $0.operation == .setAccountData && $0.target.contains("m.megolm_backup.v1") }.count == 1)
            #expect(report.keyIds["m.megolm_backup.v1"] == [])
            #expect(report.problems == ["m.megolm_backup.v1 has no copy under the default key"])
            #expect(verdict == .backupKeyMissingFromSecretStorage)
            #expect(device.sender.hookFailures == [])
        }
    }
}
