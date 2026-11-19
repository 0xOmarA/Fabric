import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Backup trust worked out for one version never lands over the trust of a version read since (EI 1.27; the audit's
/// C-8): the upload job's trust refresh, worked out on its chunk's snapshot, and the upload's and the restore's
/// "version no longer current" answers commit only while the version they were about is the one the store holds.
/// Before, they landed over the newer version's trust until the next upload chunk put it right.
@Suite(.scratchDirectory)
struct BackupTrustStaleTests {
    /// Version 1's trust refresh and both jobs' wrong-version answers about version 1 commit after version 2 was read:
    /// each is discarded as stale and version 2's trust stands; a refresh worked out for version 2 then lands.
    @Test func aTrustWorkedOutForAnOlderVersionNeverLandsOverANewerOne() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make(backup: true)
        let backup = try await UnitBackup.make(on: unit)
        var kinds = unit.unit.kinds
        try kinds.register(ReadBackupVersionKind(device: unit.unit.own, sender: UnreachableServer()))
        let creator = IntentCreator(kinds: kinds)
        let upload = BackupUploadJob(device: unit.unit.own, sender: UnreachableServer(), creator: creator)
        let restore = BackupRestoreJob(device: unit.unit.own, sender: UnreachableServer(), decryption: unit.decryption, creator: creator)
        let first = try await unit.read { snapshot throws(StoreFailure) in try BackupStateStore.current(in: snapshot).generation }
        let older = backup.version
        let second = try KnownBackupVersion(
            version: try BackupVersion("2"),
            rawAuthData: JSONValue.object(
                JSONObject(members: [JSONObject.Member(key: "public_key", value: .string(try BackupPrivateKey.generate().publicKey.base64))])).encoded())

        // Act
        try await unit.write { txn throws(StoreFailure) in
            _ = try BackupStateStore.recordRead(.known(second), trust: .keyMatchesTrustedKey, in: &txn)
        }
        let stale = try await unit.write { txn throws(StoreFailure) in
            [
                try upload.commit(.trust(TrustRefresh(trust: .untrusted, version: older, generation: first)), in: &txn),
                try upload.commit(.notCurrent(older, .wrongVersion), in: &txn),
                try restore.commit(.wrongVersion(older), in: &txn),
            ]
        }
        let standing = try await unit.read { snapshot throws(StoreFailure) in try BackupStateStore.current(in: snapshot).trust }
        let reads = try await unit.unit.intents(of: ReadBackupVersionKind.id)
        let current = try await unit.read { snapshot throws(StoreFailure) in try BackupStateStore.current(in: snapshot).generation }
        let fresh = try await unit.write { txn throws(StoreFailure) in
            try upload.commit(.trust(TrustRefresh(trust: .untrusted, version: second.version, generation: current)), in: &txn)
        }
        let refreshed = try await unit.read { snapshot throws(StoreFailure) in try BackupStateStore.current(in: snapshot).trust }

        // Assert
        #expect(stale == [.discardedStale, .discardedStale, .discardedStale])
        #expect(standing == .keyMatchesTrustedKey)
        #expect(reads == 0)
        #expect(fresh == .progressed(processed: 0))
        #expect(refreshed == .untrusted)
    }
}
