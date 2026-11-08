import FabricAccount
import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
@testable import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestServer
import FabricWork
import Testing

/// Turning key backup off through the production composition (spec "Server-side key backups": a client whose user turns
/// backup off MUST set `m.key_backup` to `{"enabled": false}`; EI 1.27, 1.28; C73; the A50 repair R196): the journaled
/// `disableBackup` runs in the owner's intent engine and writes through the runtime's `SharedDocumentSecretEditor`.
@Suite(.scratchDirectory)
struct DisableBackupRuntimeTests {
    /// Backup is on (version 1 trusted by the held key, a room key uploaded); the server answers `m.key_backup` with
    /// `{"enabled": true}` once, then with `{"enabled": false}`. `disableBackup` reads the flag, puts exactly
    /// `{"enabled": false}` with this device's mark (`KeyBackupWriterMark`) once and reads it back; the operation succeeds, the local preference is disabled in the
    /// same step, nothing creates, changes or deletes a backup version or touches `m.megolm_backup.v1`, and a room key
    /// created afterwards is not uploaded.
    @Test func disableBackupWritesKeyBackupEnabledFalseAndStopsUploads() async throws {
        // Arrange
        let launch = try await BackupLaunch.start()
        let key = try BackupPrivateKey.generate()
        try await launch.declineCrossSigning()
        try await launch.seedRooms()
        try await launch.hold(key)
        await launch.answerVersionRead(1, with: "1", openedBy: key)
        try await launch.createRoomKey(in: BackupLaunch.rooms[0])
        _ = await launch.server.awaitRequest(BackupLaunch.upload)
        _ = launch.server.answer(BackupLaunch.upload, with: .ok(["etag": "2", "count": .number(JSONNumber(1))]))
        let flag = RequestPattern(.get, await launch.accountDataPath("m.key_backup"))
        let put = RequestPattern(.put, await launch.accountDataPath("m.key_backup"))
        let backupKeyWrite = RequestPattern(.put, await launch.accountDataPath("m.megolm_backup.v1"))

        launch.server.enqueue(.response(.ok(["enabled": true])), for: flag)
        launch.server.answerAlways(flag, with: .response(.ok(["enabled": false])))
        launch.server.answerAlways(put, with: .response(.ok([:])))

        // Act
        let device = await launch.own.device
        let operation = try await launch.startOperation(PreparedIdentityOperation.disableBackup())
        let status = try await launch.ended(operation)
        let written = launch.server.exchanges(matching: put)
        let reading = try await launch.reading()
        try await launch.createRoomKey(in: BackupLaunch.rooms[1])
        let drained = try await launch.uploadJobDrained()
        let versionWrites = launch.versionWriteCount()
        let keyWrites = launch.server.count(matching: backupKeyWrite)
        let uploads = launch.server.count(matching: BackupLaunch.upload)
        let bodies = written.map(Self.body(of:))
        await launch.quit()

        // Assert
        #expect(bodies == [["enabled": false, "app.fabric.disabled_by": .string(device.rawValue)]])
        #expect(status == .ended(.succeeded))
        #expect(reading.state.preference == .disabled)
        #expect(reading.state.known?.version == (try BackupVersion("1")))
        #expect(drained)
        #expect(versionWrites == 0)
        #expect(keyWrites == 0)
        #expect(uploads == 1)
    }

    /// The JSON body of a request, when it has one.
    static func body(of exchange: ServerExchange) -> JSONValue? {
        guard case .bytes(let bytes) = exchange.request.body, let document = try? JSONDocument.parse(bytes) else {
            return nil
        }
        return try? document.root.decode(JSONValue.self)
    }
}
