import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricWork
import Testing

/// `enableBackup` and `resetBackup` against tuwunel with the backup jobs as a double (EI 1.27; the variants with
/// the real jobs are W11.6's).
extension IdentityOperationTests {
    /// `resetBackup` without consent asks the backup jobs to restore the old version and waits on their rows; once
    /// the restore finished it creates a new version signed by the master key, adopts it, writes its key under
    /// the default key in place of the old one, and only then deletes the old version: the server's version is
    /// the new one, the old one is gone, and the checker finds the new version signed and opened by the key in
    /// secret storage.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func resetBackupRestoresFirstThenReplacesKeyAndVersion() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let old = try await scenario.enableBackup(identity)
            let unlocked = try await scenario.unlock(identity.recoveryKey)
            let id = try await scenario.device.start(try PreparedIdentityOperation.resetBackup(.restoreFirst, defaultKey: unlocked))
            let device = scenario.device

            // Act
            async let ended = device.drive(id)
            var restores = device.jobs.restores.makeAsyncIterator()
            let restored = await restores.next()
            try await device.write { txn throws(StoreFailure) in try BackupRows.finishRestore(of: old, in: &txn) }
            let outcome = try await ended

            // Assert
            let current = try await scenario.driver.send("get_backup_version").member("version").decode(String.self, at: "version")
            let oldVersion = try await scenario.instance.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/room_keys/version/\(old.rawValue)"), as: scenario.alice)
            let report = try await scenario.checker.check(keys: [identity.keyBase64])
            #expect(outcome == .succeeded || outcome == .removed)
            #expect(restored == old)
            #expect(current != old.rawValue)
            #expect(device.jobs.recorded.last == .adopted(try BackupVersionID(current)))
            #expect(oldVersion.status == 404)
            #expect(report.consistent, "\(report.problems)")
            #expect(report.backup?.version == current)
        }
    }
}
