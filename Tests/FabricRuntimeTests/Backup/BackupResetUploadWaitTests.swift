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
/// by an upload nothing runs; a version it leaves current with part of the keys is deleted, so the old one is current
/// again; and the check reads the server's version, so the key in `m.megolm_backup.v1` is never replaced by one that
/// opens no current version. The upload job runs only where a test drains it: otherwise sessions wait until a test
/// records them uploaded. The unit ends each run at quiescence, so a wait that never ends fails an expectation instead
/// of hanging.
@Suite(.scratchDirectory)
struct BackupResetUploadWaitTests {
    /// The account-data type of the backup key in secret storage.
    private static let backupKeyType = "m.megolm_backup.v1"
    /// Every `POST /room_keys/version`, the create of a version.
    private static let creates = RequestPattern(.post, "/_matrix/client/v3/room_keys/version")
    /// Every `PUT /room_keys/keys`, the upload job's chunk.
    private static let uploads = RequestPattern(.put, "/_matrix/client/v3/room_keys/keys")

    /// Alice turned key backup off, and two sessions in her store were never uploaded. She resets the backup (with the
    /// consent to lose no key, so it restores nothing first), and Turn Off Key Backup waits behind it on the
    /// account-security lane. Nothing would upload her keys to a new version while backup is off, so the reset ends
    /// `backupDisabled` before it creates one: the server keeps only the old version, current, with its key in secret
    /// storage as it was, and the action behind it runs to its end in the same round.
    @Test func resetStartedWithBackupTurnedOffEndsBeforeCreatingAVersionAndFreesTheSecurityLane() async throws {
        // Arrange
        let unit = try await IdentityResetUnit.make()
        let recoveryKey = try await unit.establishIdentity()
        try await unit.enableBackup(recoveryKey)
        try await unit.disableBackup()
        try await unit.plantSessions(2)
        let keyBefore = unit.server.snapshot.accountData[Self.backupKeyType]
        let versionsBefore = unit.server.backupVersions
        let createsBefore = unit.server.home.count(matching: Self.creates)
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
        #expect(versionsBefore.count == 1)
        #expect(unit.server.backupVersions == versionsBefore)
        #expect(unit.server.home.count(matching: Self.creates) == createsBefore)
        #expect(unit.server.snapshot.accountData[Self.backupKeyType] == keyBefore)
        #expect(try await unit.sessionsWaitingForUpload() == 2)
        #expect(unit.server.unserved == [])
    }

    /// Alice resets her backup while two sessions wait for upload, so the reset waits at its upload wait, and Turn Off Key
    /// Backup waits behind it. Her other device turns key backup off, and sync applies its `m.key_backup`: nothing uploads
    /// to the new version now, and left current it would be the one a new device restores from, with part of the keys and
    /// a key only this Mac holds. The reset deletes it and ends `backupDisabled` without storing its key: the old version
    /// is the server's current one again, the store reads it as current, its key in secret storage is as it was, and the
    /// action behind the reset runs to its end in the same round.
    @Test func resetWaitingForUploadsEndsOnceAnotherDeviceTurnsBackupOff() async throws {
        // Arrange
        let unit = try await IdentityResetUnit.make()
        let recoveryKey = try await unit.establishIdentity()
        try await unit.enableBackup(recoveryKey)
        try await unit.plantSessions(2)
        let keyBefore = unit.server.snapshot.accountData[Self.backupKeyType]
        let old = try #require(unit.server.snapshot.backup).version
        let reset = try await unit.startResetBackup(.acceptedLoss(keysAtRisk: 0), recoveryKey)
        let engine = try unit.engine()
        let resetWatch = await engine.watch(reset)
        _ = try await engine.runUntilQuiescent()
        let waiting = try await unit.status(reset)
        let versionsWhileWaiting = unit.server.backupVersions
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
        let oldID = try BackupVersionID(old)
        let recorded = try await unit.read { snapshot throws(StoreFailure) in try BackupProgressRows.isCurrent(oldID, in: snapshot) }
        #expect(waiting.runningStep == 8)
        #expect(versionsWhileWaiting.count == 2)
        #expect(disableBehindTheReset == nil)
        #expect(resetEnd == .failed(.preconditionFailed))
        #expect(try await unit.status(reset) == .ended(.backupDisabled))
        #expect(disableEnd == .succeeded)
        #expect(unit.server.backupVersions == [old])
        #expect(recorded)
        #expect(unit.server.snapshot.accountData[Self.backupKeyType] == keyBefore)
        #expect(unit.server.unserved == [])
    }

    /// Alice resets her backup while two of her sessions wait for upload, so the reset waits at its upload wait, and Turn
    /// Off Key Backup waits behind it. Her other device deletes the new version (Turn Off Key Storage in another client),
    /// so the old one is the server's current version again. Production's upload job then puts the two sessions to the
    /// deleted version and the server answers `404 M_NOT_FOUND`: the job pauses uploads and asks for the version read, so
    /// the reset ends `backupVersionChanged` without storing its key or deleting a version, the store reads the old version
    /// as current, and the action behind the reset runs to its end in the same round. A job that retried the answer as a
    /// failure would leave the reset waiting, and every security action behind it, until the next relaunch.
    ///
    /// Nothing else goes to the deleted version. The engine reads the version as soon as the 404 is recorded, while the
    /// drain may still be running: if the read lands first, the drain puts the two sessions to the old version, now
    /// current again, before Turn Off Key Backup turns uploads off; otherwise nothing more uploads. Both are right, and
    /// which one happens is a race the test does not control (counting the uploads failed about once in 30 runs), so it
    /// asserts where every upload went, and that a drain once everything settled uploads nothing more.
    @Test func resetWaitingForUploadsEndsOnceTheUploadFindsTheNewVersionDeleted() async throws {
        // Arrange
        let unit = try await IdentityResetUnit.make()
        let recoveryKey = try await unit.establishIdentity()
        try await unit.enableBackup(recoveryKey)
        try await unit.storeSessions(2)
        let keyBefore = unit.server.snapshot.accountData[Self.backupKeyType]
        let old = try #require(unit.server.snapshot.backup).version
        let reset = try await unit.startResetBackup(.acceptedLoss(keysAtRisk: 0), recoveryKey)
        let engine = try unit.engine()
        let resetWatch = await engine.watch(reset)
        _ = try await engine.runUntilQuiescent()
        let waiting = try await unit.status(reset)
        let disable = try await unit.start(PreparedIdentityOperation.disableBackup())
        let disableWatch = await engine.watch(disable)
        _ = try await engine.runUntilQuiescent()
        let disableBehindTheReset = disableWatch.settled
        let deleted = try unit.server.deleteBackupAsOtherDevice()

        // Act
        try await unit.drainUploads()
        _ = try await engine.runUntilQuiescent()
        let resetEnd = resetWatch.settled
        let disableEnd = disableWatch.settled
        let uploadsBeforeTheLastDrain = unit.server.home.count(matching: Self.uploads)
        try await unit.drainUploads()
        _ = try await engine.runUntilQuiescent()
        await engine.stop()

        // Assert
        let oldID = try BackupVersionID(old)
        let recorded = try await unit.read { snapshot throws(StoreFailure) in try BackupProgressRows.isCurrent(oldID, in: snapshot) }
        let deletes = unit.server.home.count(matching: RequestPattern(.delete, pathPrefix: "/_matrix/client/v3/room_keys/version/"))
        let uploadedTo = unit.server.home.exchanges(matching: Self.uploads).map { $0.request.query.first { $0.name == "version" }?.value }
        #expect(waiting.runningStep == 8)
        #expect(deleted != old)
        #expect(disableBehindTheReset == nil)
        #expect(uploadedTo.first == deleted)
        #expect(uploadedTo.filter { $0 == deleted }.count == 1)
        #expect(uploadedTo.dropFirst().allSatisfy { $0 == old }, "\(uploadedTo)")
        #expect(uploadedTo.count == uploadsBeforeTheLastDrain)
        #expect(resetEnd == .failed(.preconditionFailed))
        #expect(try await unit.status(reset) == .ended(.backupVersionChanged))
        #expect(disableEnd == .succeeded)
        #expect(recorded)
        #expect(unit.server.backupVersions == [old])
        #expect(unit.server.snapshot.accountData[Self.backupKeyType] == keyBefore)
        #expect(deletes == 0)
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
