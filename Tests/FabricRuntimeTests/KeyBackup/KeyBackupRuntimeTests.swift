import FabricAccount
import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricWork
import Testing

/// Key backup's account data and bootstrap item through the production composition (spec "Server-side key backups",
/// `m.key_backup`: clients MUST take account of it and MUST ignore a value that is not a boolean; EI 1.12, 1.27; the A49
/// repairs R170 and R202): a `ProcessRuntime` owns the account, its sync engine applies the `/sync` answers a
/// `MemoryHomeserver` gives, its owner's first transaction asks for the version, and its own backup job uploads. A
/// composition that drops the account-data step's hand-over, the bootstrap driver or its loop is seen.
@Suite(.scratchDirectory)
struct KeyBackupRuntimeTests {
    /// A member owner asks the server for the current backup version in its first transaction: one live read, and the
    /// server receives `GET /room_keys/version`.
    @Test func acquisitionRequestsBackupVersionRead() async throws {
        // Arrange
        let launch = try await BackupLaunch.start()

        // Act
        let reading = try await launch.reading()
        let arrived = await launch.server.awaitRequest(BackupLaunch.versionRead)
        await launch.quit()

        // Assert
        #expect(reading.versionReads == 1)
        #expect(arrived != .shutDown)
    }

    /// A guest owner has no backup (EI 1.36): its first transaction asks for no version, its checklist leaves
    /// `backupDecided` pending with no work, and `m.key_backup` through its composed ingest changes nothing.
    @Test func aGuestOwnerComposesNoBackupReadDecisionOrPreference() async throws {
        // Arrange
        let launch = try await BackupLaunch.start(access: .guest)
        let ingest = await launch.launch.owner.owner.assembly.services.ingest
        let events = try KeyBackupUnit.keyBackupEvents([#"{"enabled":false}"#])

        // Act
        try await launch.launch.write { txn throws(StoreFailure) in try ingest.applyAccountData(events, in: &txn) }
        let reading = try await launch.reading()
        await launch.quit()

        // Assert
        #expect(reading.versionReads == 0)
        #expect(reading.decided == .pending)
        #expect(reading.decidedWork == .none)
        #expect(reading.state.preference == .unset)
    }

    /// Backup works: the version read finds the version this device holds the key of, and a new room key is uploaded.
    /// Then another device turns backup off and `/sync` delivers `m.key_backup {"enabled": false}`: the preference is
    /// disabled in the batch that stores the document, `backupDecided` is settled, a room key created afterwards is not
    /// uploaded (the upload job has nothing to do), and the decryption sources' backup status and the configuration verdict
    /// agree that backup is off.
    @Test func keyBackupTurnedOffElsewhereStopsUploads() async throws {
        // Arrange
        let launch = try await BackupLaunch.start()
        let key = try BackupPrivateKey.generate()
        try await launch.seedRooms()
        try await launch.hold(key)
        await launch.answerVersionRead(1, with: "1", openedBy: key)
        try await launch.createRoomKey(in: BackupLaunch.rooms[0])
        _ = await launch.server.awaitRequest(BackupLaunch.upload)
        _ = launch.server.answer(BackupLaunch.upload, with: .ok(["etag": "2", "count": .number(JSONNumber(1))]))

        // Act
        try await launch.syncKeyBackup(#"{"enabled":false}"#, batch: "s1")
        let turnedOff = try await launch.follow { $0.keyBackupStored }
        let settled = try await launch.follow { $0.decided != .pending }
        try await launch.createRoomKey(in: BackupLaunch.rooms[1])
        let drained = try await launch.uploadJobDrained()
        let answers = try await launch.backupAnswers(in: BackupLaunch.rooms[1])
        let uploads = launch.server.count(matching: BackupLaunch.upload)
        await launch.quit()

        // Assert
        #expect(turnedOff.state.preference == .disabled)
        #expect(settled.decided == .done)
        #expect(drained)
        #expect(uploads == 1)
        #expect(answers == BackupAnswers(session: .noUsableBackup, configuration: .disabled))
    }

    /// The version is read before this device holds its key (untrusted), and another device's `m.key_backup
    /// {"enabled": true}` arrives by `/sync`: the preference is enabled in the batch that stores it, and `backupDecided`
    /// waits, since no key is at hand. Then the key arrives (as secret sharing after verification stores it): backup is
    /// turned on without asking (the version becomes `keyMatchesTrustedKey`), `backupDecided` is done with the
    /// preference still enabled, and the next room key is uploaded. Each step waits for the commit that made it, so the
    /// key's commit never races the batch's (the order the deleted `keyBackupEnabledAtSignInWithAnObtainableKeyIsTurnedOn`
    /// left to the scheduler, where a key that landed first settled the item on its own, its preference unset).
    @Test func aKeyArrivingAfterKeyBackupWasEnabledElsewhereTurnsBackupOnAndUploads() async throws {
        // Arrange
        let launch = try await BackupLaunch.start()
        let key = try BackupPrivateKey.generate()
        try await launch.seedRooms()
        await launch.answerVersionRead(1, with: "1", openedBy: key)
        _ = try await launch.follow { $0.state.known != nil }
        try await launch.syncKeyBackup(#"{"enabled":true}"#, batch: "s1")
        let enabled = try await launch.follow { $0.keyBackupStored }

        // Act
        try await launch.hold(key)
        let decided = try await launch.follow { $0.decided == .done }
        try await launch.createRoomKey(in: BackupLaunch.rooms[0])
        let upload = await launch.server.awaitRequest(BackupLaunch.upload)
        await launch.quit()

        // Assert
        #expect(enabled.state.preference == .enabled)
        #expect(enabled.decided == .pending)
        #expect(decided.state.preference == .enabled)
        #expect(decided.state.trust == .keyMatchesTrustedKey)
        #expect(upload != .shutDown)
    }

    /// `m.key_backup` whose `enabled` is not a boolean, or missing, is stored like any document, and the preference stays
    /// `unset` in the same batch; `backupDecided` stays pending.
    @Test(arguments: [#"{"enabled":"yes"}"#, "{}"])
    func malformedKeyBackupPreferenceIsIgnored(_ content: String) async throws {
        // Arrange
        let launch = try await BackupLaunch.start()

        // Act
        try await launch.syncKeyBackup(content, batch: "s1")
        let stored = try await launch.follow { $0.keyBackupStored }
        await launch.quit()

        // Assert
        #expect(stored.state.preference == .unset)
        #expect(stored.decided == .pending)
    }
}
