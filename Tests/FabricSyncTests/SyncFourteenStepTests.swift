import FabricCore
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import FabricTestStore
import FabricWork
import Testing

/// The `sync` step from version 13 to 14 (DC 9.4): `outgoing.failure` also holds `keptUnencrypted` and `couldNotEncrypt`,
/// with no table change. A store at 14 stores and reads back both reasons; a build that knows only version 13 opens such a
/// store read only (its rows could hold a reason it cannot decode), is refused ownership with `schemaTooNew(14)`, and
/// leaves the file unchanged. (The step from 13, run on the checked-in `sync-v13` fixture, is `FixtureMigrationTests`'.)
@Suite(.scratchDirectory)
struct SyncFourteenStepTests {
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
        #expect(SyncModule.currentVersion == .fourteenth)
        guard case .found(let record) = read else {
            Issue.record("the row is gone")
            return
        }
        #expect(record.phase == .failed(reason))
    }

    /// A build that knows only version 13 finds a version 14 store newer than itself: it opens it read only, is refused
    /// ownership, and nothing of the file changes.
    @Test func aBuildThatKnowsOnly13OpensA14StoreReadOnlyAndLeavesItUnchanged() async throws {
        // Arrange
        let fixture = try SchemaFixture.fresh()
        let writer = try await fixture.writer()
        let room = try RoomId("!kept:example.org")
        let nid = try await SchemaFixture.write(writer) { txn throws(StoreFailure) in try txn.intern(room) }
        await writer.release()
        let older = try SchemaModuleSet.accountStore([DataCoreModule.self, WorkModule.self, SyncV13Module.self, SearchModule.self])
        let before = try FileBytes.digest(fixture.store.paths.store)

        // Act
        let outcome = try StoreOpening.openReaders(fixture.store, modules: older, connections: try ReaderCount(1), profile: .host, sealing: fixture.keys)
        let lookup = try await OpenedStore.readers(outcome).read { txn throws(StoreFailure) in try txn.lookup(room) }.value
        let refusal = await #expect(throws: OwnershipFailure.self) {
            _ = try await FileLeaseAcquirer(modules: older).acquire(fixture.store, as: .app, wait: .immediate)
        }
        let after = try FileBytes.digest(fixture.store.paths.store)

        // Assert
        #expect(OpenedStore.summary(outcome) == .readOnly(14))
        #expect(lookup == .interned(nid))
        #expect(refusal == .schemaTooNew(.fourteenth))
        #expect(after == before)
    }
}

/// `sync` as a build of version 13 declares it: the same tables, one step fewer.
private enum SyncV13Module: SchemaModule {
    /// `sync`.
    static let id = SyncModule.id
    /// Version 13.
    static let currentVersion = SchemaVersion.thirteenth
    /// As version 14 declares.
    static let minReaderBuild = SyncModule.minReaderBuild
    /// As version 14 declares.
    static let minWriterBuild = SyncModule.minWriterBuild
    /// The same tables (version 14 changed none).
    static let creation = SyncModule.creation
    /// The steps up to 13.
    static let steps = Array(SyncModule.steps.dropLast())
}
