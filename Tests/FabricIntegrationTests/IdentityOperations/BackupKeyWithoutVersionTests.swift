import FabricAPI
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricWork
import Testing

/// The key in `m.megolm_backup.v1` when no backup version exists (EI 1.26's writer invariant: no copy that opens no
/// current version stays; 1.28 step 12 b). Another client deleted the backup and left its key in secret storage. Every
/// writer of the held secrets that reads no version removes the copies it found, so none is left under the replaced
/// or another non-default key, where the verdict would ask for an older key whose adoption needs a version. The
/// checker reports such a copy too (`has copies under other keys … and no backup version exists`).
extension IdentityOperationTests {
    /// The backup was deleted elsewhere with its key left under the default key O, and this Mac, which still holds that
    /// key, reads `consistent`. Changing the recovery key removes O's copy with the others: no backup key is left, the old
    /// recovery key opens nothing, and the checker and the verdict find the configuration consistent, never a backup key
    /// under the older key.
    @Test
    func changingTheRecoveryKeyAfterTheBackupWasDeletedLeavesNoBackupKey() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let old = try await scenario.enableBackup(identity)
            try await scenario.driver.send("delete_backup", ["version": .string(old.rawValue)])
            let before = try await scenario.checker.check(keys: [identity.keyBase64])
            let seeded = Self.keyIds(of: try await scenario.accountData("m.megolm_backup.v1"))
            let heldBefore = try await scenario.device.heldKeys()[.backupDecryption]
            let verdictBefore = try await scenario.verdict()
            let change = try PreparedIdentityOperation.changeRecoveryKey(to: .random)
            let newKey = try IdentityScenario.base64(of: try #require(change.recoveryKey))

            // Act
            let changed = try await scenario.journal(change, on: scenario.device)
            let backupKey = Self.keyIds(of: try await scenario.accountData("m.megolm_backup.v1"))
            let underOld = try await scenario.checker.opened(by: identity.keyBase64)
            let report = try await scenario.checker.check(keys: [newKey])
            let verdict = try await scenario.verdict()

            // Assert
            #expect(seeded == [try #require(before.defaultKey)])
            #expect(before.problems == [])
            #expect(heldBefore != nil)
            #expect(verdictBefore == .consistent)
            #expect(changed.status == .ended(.succeeded))
            #expect(backupKey == [])
            #expect(underOld == [])
            #expect(report.backup == nil)
            #expect(report.problems == [])
            #expect(verdict == .consistent)
        }
    }

    /// Another client left a backup key only under a key that is not the default while no backup exists: the checker
    /// reports it, and the verdict asks for that older key, whose adoption cannot succeed without a version. The
    /// re-encryption under the current recovery key, the repair for a user without the older key, removes that copy, so
    /// the checker and the verdict find the configuration consistent.
    @Test
    func reencryptingWithNoBackupRemovesABackupKeyUnderAnOlderKey() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let older = try await scenario.driverKey()
            try await scenario.driverStore("m.megolm_backup.v1", secret: Self.keyThatOpensNothing, under: older, mode: "replace")
            let olderId = try SecretStorageKeyId(older.id)
            let before = try await scenario.checker.check(keys: [identity.keyBase64])
            let verdictBefore = try await scenario.verdict()
            let current = try await scenario.unlock(identity.recoveryKey)

            // Act
            let stored = try await scenario.journal(PreparedIdentityOperation.reencryptUnderDefault(current), on: scenario.device)
            let backupKey = Self.keyIds(of: try await scenario.accountData("m.megolm_backup.v1"))
            let report = try await scenario.checker.check(keys: [identity.keyBase64])
            let verdict = try await scenario.verdict()

            // Assert
            #expect(before.problems == ["m.megolm_backup.v1 has copies under other keys ['\(older.id)'] and no backup version exists"])
            #expect(verdictBefore == .secretEncryptedWithNonDefaultKey(.megolmBackupV1, olderId))
            #expect(stored.status == .ended(.succeeded))
            #expect(backupKey == [])
            #expect(report.problems == [])
            #expect(verdict == .consistent)
        }
    }

    /// A Mac with cross-signing and no recovery sets up recovery while `m.megolm_backup.v1` holds a key under a key that is
    /// not the default and no backup exists: the setup removes that copy, so the checker, given the new recovery key, and
    /// the verdict find the configuration consistent.
    @Test
    func settingUpRecoveryWithNoBackupRemovesAStaleBackupKey() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let bootstrap = try await scenario.settled(try await scenario.device.perform(try PreparedIdentityOperation.bootstrapCrossSigning()))
            let stale = try await scenario.driverKey()
            try await scenario.driverStore("m.megolm_backup.v1", secret: Self.keyThatOpensNothing, under: stale, mode: "replace")
            let verdictBefore = try await scenario.verdict()
            let setup = try PreparedIdentityOperation.setupRecovery(.random)
            let newKey = try IdentityScenario.base64(of: try #require(setup.recoveryKey))

            // Act
            let ran = try await scenario.journal(setup, on: scenario.device)
            let backupKey = Self.keyIds(of: try await scenario.accountData("m.megolm_backup.v1"))
            let report = try await scenario.checker.check(keys: [newKey])
            let verdict = try await scenario.verdict()

            // Assert
            #expect(bootstrap == .succeeded)
            #expect(verdictBefore == .noSecretStorage)
            #expect(ran.status == .ended(.succeeded))
            #expect(backupKey == [])
            #expect(report.problems == [])
            #expect(verdict == .consistent)
        }
    }

    /// 32 bytes as unpadded Base64: a backup key of no version.
    static let keyThatOpensNothing = Base64.encode(Array(repeating: UInt8(7), count: 32))
}
