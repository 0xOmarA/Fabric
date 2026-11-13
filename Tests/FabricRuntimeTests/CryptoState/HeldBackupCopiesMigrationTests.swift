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
}
