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
/// never one that finished before the reset began, nothing to wait for on a store that knows no room, and no wait left
/// once the store stops knowing that version as current.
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

    /// Alice's store knows a room, and she resets her backup restoring the old version V first. No restore job runs here,
    /// so V's room stays pending and the reset waits on it; Disable Key Backup, started then, waits behind it on the
    /// account-security lane. Her other device replaces V, and the version read every relaunch makes records the new
    /// version: the restore job restores only the current version, so nothing will fetch V's room any more. The wait ends
    /// with V's room still pending, the keys-held check reads the server's version and ends the reset
    /// `backupVersionChanged` without creating or deleting a version, and the disable runs to its end in the same round.
    @Test func resetRestoringFirstEndsOnceTheOldVersionIsNoLongerCurrentAndFreesTheSecurityLane() async throws {
        // Arrange
        let unit = try await IdentityResetUnit.make()
        let recoveryKey = try await unit.establishIdentity()
        try await unit.enableBackup(recoveryKey)
        try await unit.learnRoom(try BackupUnitStore.room())
        let old = try BackupVersion(try #require(unit.server.snapshot.backup).version)
        let reset = try await unit.startResetBackup(.restoreFirst, recoveryKey)
        let engine = try unit.engine()
        let resetWatch = await engine.watch(reset)
        _ = try await engine.runUntilQuiescent()
        let waiting = try await RestoreWaitLook.read(reset, settled: resetWatch.settled, rows: old, in: unit)
        let disable = try await unit.start(PreparedIdentityOperation.disableBackup())
        let disableWatch = await engine.watch(disable)
        _ = try await engine.runUntilQuiescent()
        let disableBehindTheReset = disableWatch.settled

        // Act
        let replacement = try unit.server.replaceBackupAsOtherDevice()
        try await unit.requestBackupVersionRead()
        _ = try await engine.runUntilQuiescent()
        let ended = try await RestoreWaitLook.read(reset, settled: resetWatch.settled, rows: old, in: unit)
        let disableEnd = disableWatch.settled
        await engine.stop()

        // Assert
        let pending = RestoreSummary(pending: 1, done: 0, failed: 0, imported: 0, rejected: 0)
        let replacementID = try BackupVersionID(replacement)
        let recorded = try await unit.read { snapshot throws(StoreFailure) in try BackupProgressRows.isCurrent(replacementID, in: snapshot) }
        #expect(waiting == RestoreWaitLook(settled: nil, standing: .running(step: 3), rows: pending))
        #expect(disableBehindTheReset == nil)
        #expect(ended == RestoreWaitLook(settled: .failed(.preconditionFailed), standing: .ended(.backupVersionChanged), rows: pending))
        #expect(disableEnd == .succeeded)
        #expect(try await unit.status(disable) == .ended(.succeeded))
        #expect(recorded)
        #expect(unit.server.snapshot.backup?.version == replacement)
        #expect(unit.server.unserved == [])
    }
}

/// Where a reset that restores first stands: its intent's outcome, its journal's account and the old version's restore
/// rows.
private struct RestoreWaitLook: Equatable {
    /// The outcome its engine watch saw, `nil` while it runs.
    let settled: IntentOutcome?
    /// The journal's account.
    let standing: JournalStanding
    /// The old version's restore rows.
    let rows: RestoreSummary

    /// Reads them for `reset` on a fresh snapshot of `unit`'s store.
    static func read(_ reset: IntentID, settled: IntentOutcome?, rows version: BackupVersion, in unit: IdentityResetUnit) async throws
        -> RestoreWaitLook
    {
        let rows = try await unit.read { snapshot throws(StoreFailure) in try RestoreProgressStore.summary(version, in: snapshot) }
        return RestoreWaitLook(settled: settled, standing: JournalStanding(try await unit.status(reset)), rows: rows)
    }
}

/// A journal's account with its step as a number.
private enum JournalStanding: Equatable {
    /// Running at this step.
    case running(step: Int64)
    /// Ended this way.
    case ended(IdentityOperationEnd)
    /// Anything else, as described.
    case other(String)

    /// The standing `status` gives.
    init(_ status: IdentityOperationStatus) {
        switch status {
        case .running(let step): self = .running(step: step.number)
        case .ended(let end): self = .ended(end)
        case .unknown, .compensating: self = .other(String(describing: status))
        }
    }
}
