import FabricAPI
import FabricE2EE
import FabricStore
import FabricTestScratchTesting
import FabricTestServer
import FabricWork
import Testing

/// The wait `resetBackup` makes for this Mac's keys to reach the version it created (EI 1.27, journal step 8) and the
/// check before its key step (step 9), with production's operations, row waiter and backup-version recorder: the wait
/// ends once nothing uploads those keys to that version any more, naming why, so the account-security lane is never held
/// by an upload nothing runs; and the check reads the server's version, so the key in `m.megolm_backup.v1` is never
/// replaced by one that opens no current version. No upload job runs in the unit: sessions wait until a test records
/// them uploaded, and the unit ends each run at quiescence, so a wait that never ends fails an expectation instead of
/// hanging.
@Suite(.scratchDirectory)
struct BackupResetUploadWaitTests {
    /// The account-data type of the backup key in secret storage.
    private static let backupKeyType = "m.megolm_backup.v1"

    /// Alice turned key backup off, and two sessions in her store were never uploaded. She resets the backup (with the
    /// consent to lose no key, so it restores nothing first), and Turn Off Key Backup waits behind it on the
    /// account-security lane. The reset creates and adopts a new version, to which nothing uploads while backup is off:
    /// it ends `backupDisabled` at its upload wait without storing the new key, and the action behind it runs to its end
    /// in the same round.
    @Test func resetWithBackupTurnedOffEndsAtItsUploadWaitAndFreesTheSecurityLane() async throws {
        // Arrange
        let unit = try await IdentityResetUnit.make()
        let recoveryKey = try await unit.establishIdentity()
        try await unit.enableBackup(recoveryKey)
        try await unit.disableBackup()
        try await unit.plantSessions(2)
        let keyBefore = unit.server.snapshot.accountData[Self.backupKeyType]
        let reset = try await unit.startResetBackup(.acceptedLoss(keysAtRisk: 0), recoveryKey)
        let disable = try await unit.start(PreparedIdentityOperation.disableBackup())
        let engine = try unit.engine()
        let resetWatch = await engine.watch(reset)
        let disableWatch = await engine.watch(disable)

        // Act
        _ = try await engine.runUntilQuiescent()
        let resetEnd = resetWatch.settled
        let disableEnd = disableWatch.settled
        await engine.stop()

        // Assert
        #expect(resetEnd == .failed(.preconditionFailed))
        #expect(try await unit.status(reset) == .ended(.backupDisabled))
        #expect(disableEnd == .succeeded)
        #expect(try await unit.status(disable) == .ended(.succeeded))
        #expect(unit.server.snapshot.accountData[Self.backupKeyType] == keyBefore)
        #expect(try await unit.sessionsWaitingForUpload() == 2)
        #expect(unit.server.unserved == [])
    }

    /// Alice resets her backup while two sessions wait for upload, so the reset waits at its upload wait, and Turn Off Key
    /// Backup waits behind it. Her other device turns key backup off, and sync applies its `m.key_backup`: nothing uploads
    /// to the new version now, so the reset ends `backupDisabled` without storing the new key, and the action behind it
    /// runs to its end in the same round.
    @Test func resetWaitingForUploadsEndsOnceAnotherDeviceTurnsBackupOff() async throws {
        // Arrange
        let unit = try await IdentityResetUnit.make()
        let recoveryKey = try await unit.establishIdentity()
        try await unit.enableBackup(recoveryKey)
        try await unit.plantSessions(2)
        let keyBefore = unit.server.snapshot.accountData[Self.backupKeyType]
        let reset = try await unit.startResetBackup(.acceptedLoss(keysAtRisk: 0), recoveryKey)
        let engine = try unit.engine()
        let resetWatch = await engine.watch(reset)
        _ = try await engine.runUntilQuiescent()
        let waiting = try await unit.status(reset)
        let disable = try await unit.start(PreparedIdentityOperation.disableBackup())
        let disableWatch = await engine.watch(disable)
        _ = try await engine.runUntilQuiescent()
        let disableBehindTheReset = disableWatch.settled

        // Act
        try await unit.applyKeyBackupPreference(enabled: false)
        _ = try await engine.runUntilQuiescent()
        let resetEnd = resetWatch.settled
        let disableEnd = disableWatch.settled
        await engine.stop()

        // Assert
        #expect(waiting.runningStep == 8)
        #expect(disableBehindTheReset == nil)
        #expect(resetEnd == .failed(.preconditionFailed))
        #expect(try await unit.status(reset) == .ended(.backupDisabled))
        #expect(disableEnd == .succeeded)
        #expect(unit.server.snapshot.accountData[Self.backupKeyType] == keyBefore)
        #expect(unit.server.unserved == [])
    }

    /// Alice resets her backup while two sessions wait for upload, so the reset waits at its upload wait, and Turn Off Key
    /// Backup waits behind it. Her other device replaces the new version with one of its own, and a version read records
    /// that: nothing uploads to the reset's version any more, so the reset ends `backupVersionChanged` without storing its
    /// key, and the action behind it runs to its end in the same round.
    @Test func resetWaitingForUploadsEndsOnceAnotherDeviceReplacesTheNewVersion() async throws {
        // Arrange
        let unit = try await IdentityResetUnit.make()
        let recoveryKey = try await unit.establishIdentity()
        try await unit.enableBackup(recoveryKey)
        try await unit.plantSessions(2)
        let keyBefore = unit.server.snapshot.accountData[Self.backupKeyType]
        let reset = try await unit.startResetBackup(.acceptedLoss(keysAtRisk: 0), recoveryKey)
        let engine = try unit.engine()
        let resetWatch = await engine.watch(reset)
        _ = try await engine.runUntilQuiescent()
        let waiting = try await unit.status(reset)
        let disable = try await unit.start(PreparedIdentityOperation.disableBackup())
        let disableWatch = await engine.watch(disable)
        _ = try await engine.runUntilQuiescent()
        let disableBehindTheReset = disableWatch.settled

        // Act
        let replacement = try unit.server.replaceBackupAsOtherDevice()
        try await unit.requestBackupVersionRead()
        _ = try await engine.runUntilQuiescent()
        let resetEnd = resetWatch.settled
        let disableEnd = disableWatch.settled
        await engine.stop()

        // Assert
        let replacementID = try BackupVersionID(replacement)
        let recorded = try await unit.read { snapshot throws(StoreFailure) in try BackupProgressRows.isCurrent(replacementID, in: snapshot) }
        #expect(waiting.runningStep == 8)
        #expect(disableBehindTheReset == nil)
        #expect(resetEnd == .failed(.preconditionFailed))
        #expect(try await unit.status(reset) == .ended(.backupVersionChanged))
        #expect(disableEnd == .succeeded)
        #expect(recorded)
        #expect(unit.server.snapshot.backup?.version == replacement)
        #expect(unit.server.snapshot.accountData[Self.backupKeyType] == keyBefore)
        #expect(unit.server.unserved == [])
    }

    /// Alice resets her backup while two sessions wait for upload, so the reset waits at its upload wait. Her other device
    /// replaces the new version with one of its own, which this store has not read, and the upload job then records both
    /// sessions as uploaded (the server took them before the replacement). The wait ends with nothing left to upload; the
    /// check before the key step reads the server's version, finds the other device's, and ends the reset
    /// `backupVersionChanged`: the key in `m.megolm_backup.v1` stays as it was and no version is deleted.
    @Test func resetEndsBeforeItsKeyStepWhenTheServerHoldsAnotherVersionOnceTheUploadsDrained() async throws {
        // Arrange
        let unit = try await IdentityResetUnit.make()
        let recoveryKey = try await unit.establishIdentity()
        try await unit.enableBackup(recoveryKey)
        try await unit.plantSessions(2)
        let keyBefore = unit.server.snapshot.accountData[Self.backupKeyType]
        let reset = try await unit.startResetBackup(.acceptedLoss(keysAtRisk: 0), recoveryKey)
        let engine = try unit.engine()
        let resetWatch = await engine.watch(reset)
        _ = try await engine.runUntilQuiescent()
        let waiting = try await unit.status(reset)

        // Act
        let replacement = try unit.server.replaceBackupAsOtherDevice()
        try await unit.recordPlantedSessionsUploaded(2)
        _ = try await engine.runUntilQuiescent()
        let resetEnd = resetWatch.settled
        await engine.stop()

        // Assert
        let deletes = unit.server.home.count(matching: RequestPattern(.delete, pathPrefix: "/_matrix/client/v3/room_keys/version/"))
        #expect(waiting.runningStep == 8)
        #expect(resetEnd == .failed(.preconditionFailed))
        #expect(try await unit.status(reset) == .ended(.backupVersionChanged))
        #expect(try await unit.sessionsWaitingForUpload() == 0)
        #expect(unit.server.snapshot.backup?.version == replacement)
        #expect(unit.server.snapshot.accountData[Self.backupKeyType] == keyBefore)
        #expect(deletes == 0)
        #expect(unit.server.unserved == [])
    }
}

/// The step of a running operation, which the tests compare as a number.
extension IdentityOperationStatus {
    /// The journal step a running operation is at, `nil` for any other standing.
    fileprivate var runningStep: Int64? {
        guard case .running(let step) = self else {
            return nil
        }
        return step.number
    }
}
