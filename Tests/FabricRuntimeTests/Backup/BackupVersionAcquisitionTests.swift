import FabricAPI
import FabricAccount
import FabricCore
@testable import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import Testing

/// The backup version read at acquisition (EI 1.27) as the production owner composes it: whichever role acquires the
/// account asks the server for its current backup version (`GET /room_keys/version`, `e2ee.readBackupVersion`), so the
/// backup jobs start from the version the server holds now rather than the one an earlier lease last read.
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(1)))
struct BackupVersionAcquisitionTests {
    /// A process of `role` acquires a signed-in account whose store has never read a backup version; its owner sends
    /// one `GET /room_keys/version` (the silent server holds it, as an unanswered read stays live) without anything
    /// else asking for one: no `m.key_backup` arrived, no upload was rejected and no backup job ran.
    @Test(arguments: [RuntimeRole.app, .agent])
    func ownerReadsTheBackupVersionAtAcquisition(role: RuntimeRole) async throws {
        // Arrange
        let unit = try await RuntimeUnit.make(role: role)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = Task { await runtime.run() }

        // Act
        await recorder.waitForOwning()
        await unit.server.waitForBackupVersionReads(1)
        let reads = unit.server.backupVersionReads
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(reads == 1)
    }
}
