import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The on-demand backup fetch against tuwunel and vodozemac (EI 1.27 "On-demand fetch", 1.20, 1.22).
@Suite(.scratchDirectory)
struct BackupFetchIntegrationTests {
    /// The full restore has already passed the room. A fetch of a session the backup holds (made by vodozemac)
    /// stores it with provenance `backup(version)`; a fetch of a session the backup does not hold is reported as
    /// awaiting the backup only while it is outstanding, and as `noUsableBackup` (so a key request may follow)
    /// once the server answered `M_NOT_FOUND`. Level L1 (tuwunel) and L2 (vodozemac made the session).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func fetchStoresBackedUpSessionAndSettlesAbsentOne() async throws {
        try await BackupScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let nio = try await scenario.nio(bob)
            try await nio.syncOnce()
            try await scenario.device.track([bob.userID])
            let bobKeys = try #require(try await DeviceRows.keys(of: bob.userID, device: bob.deviceID, on: scenario.device))
            let key = try BackupPrivateKey.generate()
            let version = try await scenario.createVersion(for: key, as: scenario.alice)
            let room = try RoomId("!fetched:example.org")
            let held = try await VodozemacPeer.with { oracle in
                try await BackedUpSessions.put(1, room: room, sender: bobKeys, key: key, version: version, oracle: oracle, scenario: scenario)
            }
            let present = try FabricCore.MegolmSessionId(try #require(held.first))
            let absent = try FabricCore.MegolmSessionId(Megolm.newOutbound().sessionId.value)
            try await scenario.readVersion()
            _ = try await scenario.adopt(key)
            let fetches = BackupFetches(creator: scenario.device.creator)
            let backupVersion = try BackupVersion(version)
            let ensured = try await scenario.device.store.write { txn throws(StoreFailure) in
                try RestoreProgressStore.markRestored(try txn.intern(room), version: backupVersion, imported: 0, rejected: 0, in: &txn)
                return [try fetches.ensure(present, room: room, in: &txn), try fetches.ensure(absent, room: room, in: &txn)]
            }
            let whileOutstanding = try await FetchStatus.of(absent, in: room, on: scenario.device)

            // Act
            try await scenario.device.settle()

            // Assert
            await nio.stop()
            let afterAnswer = try await FetchStatus.of(absent, in: room, on: scenario.device)
            let provenances = try await DeviceRows.provenances(of: [present.rawValue, absent.rawValue], on: scenario.device)
            #expect(ensured == [true, true])
            #expect(whileOutstanding == .fetchPending)
            #expect(afterAnswer == .noUsableBackup)
            #expect(provenances == [.backup])
        }
    }
}

/// The backup's answer for one session as the decryption service would read it.
private enum FetchStatus {
    /// The answer for `session` of `room` on `device`.
    static func of(_ session: FabricCore.MegolmSessionId, in room: RoomId, on device: BackupDevice) async throws -> BackupForSession {
        try await device.store.write { txn throws(StoreFailure) in try KeyBackupStatus().status(of: session, in: room, txn: txn) }
    }
}
