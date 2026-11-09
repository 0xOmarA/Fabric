import FabricAPI
import FabricCore
import FabricE2EE
import FabricStore
import FabricTestHarness
import FabricWork
import Foundation
import Testing

/// `resetBackup` with and without the default key (EI 1.27 "Replacing a usable backup"): Reset Key Backup… asks for the
/// recovery key first, so the new backup key is stored under the default key; a user who goes on without it gets a reset
/// that removes every backup key copy in secret storage, since none opens the new version, so the configuration verdict
/// asks for the recovery key until it is entered and never reads `consistent` over a copy that opens nothing.
extension IdentityOperationTests {
    /// Fabric set up recovery and the backup, and the user resets the backup with the recovery key: the new version is
    /// current and signed by the master key, the old one is gone, `m.megolm_backup.v1` holds only the new key under the
    /// default key, which the checker opens to the new version's public key, and Fabric's verdict is `consistent`.
    @Test
    func resetBackupWithTheRecoveryKeyStoresTheNewKeyUnderTheDefaultKey() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let old = try await scenario.enableBackup(identity)
            let unlocked = try await scenario.unlock(identity.recoveryKey)

            // Act
            let outcome = try await Self.reset(old, defaultKey: unlocked, in: scenario)
            let report = try await scenario.checker.check(keys: [identity.keyBase64])
            let verdict = try await scenario.verdict()

            // Assert
            let current = try #require(report.backup?.version)
            #expect(outcome == .succeeded || outcome == .removed, "\(outcome)")
            #expect(current != old.rawValue)
            #expect(scenario.device.jobs.recorded.last == .adopted(try BackupVersionID(current)))
            #expect(try await Self.versionStatus(old, in: scenario) == 404)
            #expect(report.backup?.signedByMaster == true)
            #expect(report.keyIds["m.megolm_backup.v1"] == [report.defaultKey].compactMap { $0 })
            #expect(report.problems == [])
            #expect(verdict == .consistent)
        }
    }

    /// The reviewer's case: the user resets the backup without the recovery key (the pane holds none after a relaunch,
    /// and the user goes on without typing it). The new version's key cannot be stored, so the reset removes the old
    /// version's copy from `m.megolm_backup.v1` instead of leaving a key that opens no current version: secret storage
    /// then holds no backup key, the checker reports exactly that, and Fabric's verdict is
    /// `backupKeyMissingFromSecretStorage`, so the app asks for the recovery key. Once the user enters it, the verdict's
    /// repair stores this Mac's key and both the checker and the verdict find the configuration consistent.
    @Test
    func resetBackupWithoutTheRecoveryKeyRemovesTheReplacedKeyAndAsksForTheKey() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let old = try await scenario.enableBackup(identity)
            let before = try await scenario.checker.check(keys: [identity.keyBase64])

            // Act
            let outcome = try await Self.reset(old, defaultKey: nil, in: scenario)
            let report = try await scenario.checker.check(keys: [identity.keyBase64])
            let verdict = try await scenario.verdict()
            let unlocked = try await scenario.unlock(identity.recoveryKey)
            let repair = try await scenario.settled(try await scenario.device.perform(PreparedIdentityOperation.reencryptUnderDefault(unlocked)))
            let repaired = try await scenario.checker.check(keys: [identity.keyBase64])
            let repairedVerdict = try await scenario.verdict()

            // Assert
            let current = try #require(report.backup?.version)
            #expect(before.keyIds["m.megolm_backup.v1"] == [before.defaultKey].compactMap { $0 })
            #expect(outcome == .succeeded || outcome == .removed, "\(outcome)")
            #expect(current != old.rawValue)
            #expect(scenario.device.jobs.recorded.last == .adopted(try BackupVersionID(current)))
            #expect(try await Self.versionStatus(old, in: scenario) == 404)
            #expect(report.backup?.signedByMaster == true)
            #expect(report.keyIds["m.megolm_backup.v1"] == [])
            #expect(report.problems == ["m.megolm_backup.v1 has no copy under the default key"])
            #expect(verdict == .backupKeyMissingFromSecretStorage)
            #expect(repair == .succeeded || repair == .removed, "\(repair)")
            #expect(repaired.backup?.version == current)
            #expect(repaired.problems == [])
            #expect(repairedVerdict == .consistent)
        }
    }

    /// Runs `resetBackup` without consent over `old`, playing the restore it asks for, and returns how it settled.
    private static func reset(_ old: BackupVersionID, defaultKey: UnlockedSecretStorageKey?, in scenario: IdentityScenario) async throws
        -> IntentOutcome
    {
        let device = scenario.device
        let id = try await device.start(try PreparedIdentityOperation.resetBackup(.restoreFirst, defaultKey: defaultKey))
        let restores = device.jobs.restores
        async let ended = device.drive(id, stimulus: .testCommits)
        _ = await NamedWait.until("the reset asks for a restore") { await restores.first { _ in true } }
        try await device.write { txn throws(StoreFailure) in try BackupRows.finishRestore(of: old, in: &txn) }
        return try await ended
    }

    /// The status the server answers for `version`.
    private static func versionStatus(_ version: BackupVersionID, in scenario: IdentityScenario) async throws -> Int {
        try await scenario.server.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/room_keys/version/\(version.rawValue)"), as: scenario.alice
        ).status
    }
}
