import FabricAccount
import FabricCore
import FabricE2EE
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// What the `e2ee` module's step from version 3 makes of a store that restored its backup before held copies existed
/// (`E2EETables.heldBackupCopiesStep`). That restore dropped every copy whose owner it could not name, so every room
/// it finished must be restored again, from the key the store already holds and without the recovery key being entered
/// again; a room still pending or failed keeps its state.
@Suite(.serialized, .scratchDirectory)
struct HeldBackupCopiesMigrationTests {
    /// The checked-in version 3 fixture, given a restore with one room done, one pending and one failed, is migrated by
    /// the owner to this build's version: the done room is pending again, the others are unchanged, its counts are
    /// kept, and both new tables exist and are empty. Without the step's `UPDATE` the done room stays done, and the
    /// restore never runs again on a Mac that restored before.
    @Test func roomsAnEarlierRestoreFinishedAreRestoredAgainAfterTheUpgrade() async throws {
        // Arrange
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .third)
        let file = store.store.paths.store
        try RawFile.execute(
            """
            INSERT INTO restore_progress (version, room_nid, state, imported, rejected) VALUES
              ('7', 1, 2, 40, 3), ('7', 2, 1, 0, 0), ('7', 3, 3, 5, 0)
            """,
            on: file)

        // Act
        let writer = try await store.writer()
        _ = try await writer.runPendingMigrations(store.modules, trace: TraceID.random(), context: CryptoStore.context)
        await writer.release()
        let version = try RawFile.integer("SELECT version FROM schema_module WHERE module = 'e2ee'", on: file)
        let states = try [1, 2, 3].map { room in
            try RawFile.integer("SELECT state FROM restore_progress WHERE version = '7' AND room_nid = \(room)", on: file)
        }
        let imported = try RawFile.integer("SELECT imported FROM restore_progress WHERE version = '7' AND room_nid = 1", on: file)
        let held = try RawFile.integer("SELECT count(*) FROM backup_held_copy", on: file)
        let asked = try RawFile.integer("SELECT count(*) FROM backup_fetch_asked", on: file)

        // Assert
        #expect(version == E2EEModule.currentVersion.value)
        #expect(states == [1, 1, 3])
        #expect(imported == 40)
        #expect(held == 0)
        #expect(asked == 0)
    }

    /// A build from before held copies, whose `e2ee` module knows version 3, meets a store this build took to version 4:
    /// its owner refuses the store (`schemaTooNew(4)`, which the app shows as storage it may only read and waits for a
    /// newer build), its readers open the store read-only at version 4, and the file keeps its exact bytes.
    @Test func aBuildThatKnowsVersionThreeRefusesTheStoreAndLeavesItUnchanged() async throws {
        // Arrange
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .fourth)
        let older = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [AccountModule.self, VersionThreeE2EEModule.self])
        let before = try RawFile.digest(store.store.paths.store)

        // Act
        let acquisition: OwnershipFailure?
        do {
            _ = try await FileLeaseAcquirer(modules: older).acquire(store.store, as: .app, wait: .immediate)
            acquisition = nil
        } catch let failure as OwnershipFailure {
            acquisition = failure
        }
        let opening = OpeningSummary(
            try StoreOpening.openReaders(store.store, modules: older, connections: try ReaderCount(1), profile: .host, sealing: store.keys))
        let after = try RawFile.digest(store.store.paths.store)

        // Assert
        #expect(E2EEModule.currentVersion == .fourth)
        #expect(acquisition == .schemaTooNew(.fourth))
        #expect(opening == .readOnly(.fourth))
        #expect(after == before)
    }
}

/// The `e2ee` module as a build before held copies declared it: version 3, with the steps to 3.
enum VersionThreeE2EEModule: SchemaModule {
    /// `e2ee`.
    static let id = E2EEModule.id
    /// Version 3.
    static let currentVersion = SchemaVersion.third
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// Never run here: the store exists.
    static let creation = E2EEModule.creation
    /// The steps to version 3.
    static let steps = Array(E2EEModule.steps.prefix(2))
    /// As the module requires.
    static let requires = E2EEModule.requires
}
