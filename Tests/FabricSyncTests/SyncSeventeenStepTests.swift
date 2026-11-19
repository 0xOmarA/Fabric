import FabricCore
import FabricStore
@testable import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import FabricWork
import Foundation
import Testing

/// The `sync` step from version 16 to 17 (DC 9.4): `outgoing.failure` also holds `keptUnencrypted` and `couldNotEncrypt`,
/// with no table change. A store at 17 stores and reads back both reasons; a build that knows only version 16 opens such a
/// store read only (its rows could hold a reason it cannot decode), is refused ownership with `schemaTooNew(17)`, and
/// leaves the file unchanged. (The step from 16, run on the checked-in `sync-v16` fixture, is `FixtureMigrationTests`'.)
@Suite(.scratchDirectory)
struct SyncSeventeenStepTests {
    /// Both reasons are written and read back as written.
    @Test(arguments: [SendFailure.keptUnencrypted, .couldNotEncrypt]) func eachNewReasonIsStoredAndReadBack(_ reason: SendFailure) async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let send = try SendHarness.text("held")
        try await harness.submit(send)

        // Act
        try await harness.write { txn throws(StoreFailure) in
            guard case .found(let record) = try OutgoingRows.record(of: send.transaction, in: txn) else {
                return
            }
            try OutgoingRows.setPhase(.failed(reason), of: record, in: &txn)
        }
        let read = try await harness.outgoing(send.transaction)

        // Assert
        #expect(SyncModule.steps.contains { $0.from == .sixteenth && $0.statements.isEmpty && $0.followUp == .schemaOnly })
        guard case .found(let record) = read else {
            Issue.record("the row is gone")
            return
        }
        #expect(record.phase == .failed(reason))
    }

    /// A build that knows only version 16 finds a version 17 store newer than itself: it opens it read only, is refused
    /// ownership, and nothing of the file changes.
    @Test func aBuildThatKnowsOnly16OpensA17StoreReadOnlyAndLeavesItUnchanged() async throws {
        // Arrange
        let fixture = try SchemaFixture(
            rootURL: TestScratch.newFolder(named: "sync-v17"), modules: AccountSchema.dataCoreModuleSet(), creation: .useExisting)
        try FileManager.default.createDirectory(at: fixture.store.paths.directory, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: FixtureContent.url(.sync, .seventeenth), to: fixture.store.paths.store)
        let room = try RoomId(FixtureContent.rooms[0])
        let original = try await fixture.readers().read { txn throws(StoreFailure) in try txn.lookup(room) }.value
        guard case .interned(let nid) = original else {
            Issue.record("the fixture room could not be read")
            return
        }
        let older = try SchemaModuleSet.accountStore([DataCoreModule.self, WorkModule.self, SyncV16Module.self, SearchModule.self])
        let before = try FileBytes.digest(fixture.store.paths.store)

        // Act
        let outcome = try StoreOpening.openReaders(fixture.store, modules: older, connections: try ReaderCount(1), profile: .host, sealing: fixture.keys)
        let lookup = try await OpenedStore.readers(outcome).read { txn throws(StoreFailure) in try txn.lookup(room) }.value
        let refusal = await #expect(throws: OwnershipFailure.self) {
            _ = try await FileLeaseAcquirer(modules: older).acquire(fixture.store, as: .app, wait: .immediate)
        }
        let after = try FileBytes.digest(fixture.store.paths.store)

        // Assert
        #expect(OpenedStore.summary(outcome) == .readOnly(17))
        #expect(lookup == .interned(nid))
        #expect(refusal == .schemaTooNew(.seventeenth))
        #expect(after == before)
    }
}

/// `sync` as a build of version 16 declares it: the same tables, one step fewer.
private enum SyncV16Module: SchemaModule {
    /// `sync`.
    static let id = SyncModule.id
    /// Version 16.
    static let currentVersion = SchemaVersion.sixteenth
    /// As version 17 declares.
    static let minReaderBuild = SyncModule.minReaderBuild
    /// As version 17 declares.
    static let minWriterBuild = SyncModule.minWriterBuild
    /// The same tables (version 17 changed none).
    static let creation = Array(SyncModule.creation.dropLast())
    /// The steps up to 16.
    static let steps = SyncModule.steps.filter { $0.from < currentVersion }
}
