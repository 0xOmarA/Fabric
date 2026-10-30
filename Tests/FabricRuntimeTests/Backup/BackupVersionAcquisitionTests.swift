import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
@testable import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// The backup version read at acquisition (EI 1.27) as the production owner composes it: whichever role acquires the
/// account asks the server for its current backup version (`GET /room_keys/version`, `e2ee.readBackupVersion`), so the
/// backup jobs start from the version the server holds now rather than the one an earlier lease last read.
///
/// The runtime, the custodian's Keychain deadlines and the authorization monitor run on one manual time source that
/// nothing advances: every Keychain answer beats its deadline and no retry, backoff or safety pass can fire, so the
/// only requests are those acquisition itself makes, and every wait is for an event.
@Suite(.serialized, .scratchDirectory)
struct BackupVersionAcquisitionTests {
    /// A process of `role` acquires a signed-in account whose store has never read a backup version; its owner's
    /// acquisition transaction creates exactly one `e2ee.readBackupVersion` intent, committed before the account is
    /// reported owned, and the owner sends exactly one `GET /room_keys/version` (the silent server holds it, as an
    /// unanswered read stays live) without anything else asking for one: no `m.key_backup` arrived, no upload was
    /// rejected and no backup job ran. The request is awaited only once the intent exists, so an acquisition that asks
    /// for no read fails at once instead of waiting; the count is read after the runtime quit, so it is final.
    @Test(arguments: [RuntimeRole.app, .agent])
    func ownerReadsTheBackupVersionAtAcquisitionOnManualRuntime(role: RuntimeRole) async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(
            role: role, suspending: time.suspending, continuous: time.continuous)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = Task { await runtime.run() }

        // Act
        await recorder.waitForOwning()
        let owner = await runtime.coordinator.runtime(of: account.key)
        let intents = try await owner?.readers.read { snapshot throws(StoreFailure) in
            try snapshot.query(AcquisitionIntentQuery.ofKind, ReadBackupVersionKind.id.rawValue).count
        }.value
        if let intents, intents > 0 {
            await unit.server.waitForBackupVersionReads(1)
        }
        await runtime.quit(.terminating)
        await running.value
        let reads = unit.server.backupVersionReads

        // Assert
        #expect(intents == 1)
        #expect(reads == 1)
    }
}

/// The intents of one kind in the owned store.
private enum AcquisitionIntentQuery: StoreQuery {
    /// By kind.
    case ofKind

    /// The kind.
    typealias Bindings = String
    /// The intent ID's bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT intent_id FROM intent WHERE kind = ?" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
