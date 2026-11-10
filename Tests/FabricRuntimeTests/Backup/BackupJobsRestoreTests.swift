import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// The restore FabricRuntime starts for `resetBackup` (EI 1.27, C73): a fresh full restore of the version to replace,
/// never one that finished before the reset began, and nothing to wait for on a store that knows no room.
@Suite(.scratchDirectory)
struct BackupJobsRestoreTests {
    /// The version's restore finished before the reset (its room done, with counts): starting the reset's restore sets
    /// the room pending again with no counts, so the restore job fetches what the version holds now.
    @Test func resetRestoreRestartsARestoreThatFinishedEarlier() async throws {
        // Arrange
        let bound = try await CryptoStore.bound()
        let version = try BackupVersion("1")
        let versionID = try BackupVersionID("1")
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            let room = try txn.intern(try BackupUnitStore.room())
            try RestoreProgressStore.seed(version, in: &txn)
            try RestoreProgressStore.record(room, version: version, imported: 3, rejected: 1, state: .done, in: &txn)
        }

        // Act
        let restarted = try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            try BackupJobs().startRestore(of: versionID, in: &txn)
            return try RestoreProgressStore.summary(version, in: txn)
        }.value

        // Assert
        #expect(restarted == RestoreSummary(pending: 1, done: 0, failed: 0, imported: 0, rejected: 0))
    }

    /// A fresh account with no rooms sets up recovery and turns backup on, then resets the backup restoring the old version
    /// first, with production's restore starter and row waiter. The key this device holds opens the old version, so the
    /// reset restarts its restore, which seeds no row: no room is left to fetch, the wait ends at once, and the reset
    /// replaces the version in the same round instead of waiting for a room that may never come (the unit throws `stuck`
    /// when a round ends quiescent with the reset still live, which is how the wait for a restore that never starts ends).
    @Test func resetRestoringFirstOnAnAccountWithoutRoomsReplacesTheVersion() async throws {
        // Arrange
        let unit = try await IdentityResetUnit.make()
        let recoveryKey = try await unit.establishIdentity()
        try await unit.enableBackup(recoveryKey)
        let before = try #require(unit.server.snapshot.backup)
        let knowsARoom = try await unit.read { snapshot throws(StoreFailure) in try RestoreProgressStore.hasRoomsToSeed(in: snapshot) }

        // Act
        let reset = try await unit.resetBackup(.restoreFirst, recoveryKey)

        // Assert
        let after = unit.server.snapshot
        let report = KeyServerChecker.check(after, keys: [try SecretStorageKey(recoveryKey: recoveryKey)])
        let old = try BackupVersion(before.version)
        let restoreRows = try await unit.read { snapshot throws(StoreFailure) in try RestoreProgressStore.summary(old, in: snapshot) }
        #expect(!knowsARoom)
        #expect(reset.outcome == .succeeded)
        #expect(reset.status == .ended(.succeeded))
        #expect(after.backup?.version != nil)
        #expect(after.backup?.version != before.version)
        #expect(report.consistent, "\(report.problems)")
        #expect(restoreRows == RestoreSummary(pending: 0, done: 0, failed: 0, imported: 0, rejected: 0))
        #expect(unit.server.unserved == [])
    }
}
