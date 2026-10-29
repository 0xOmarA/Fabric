import FabricCore
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The `sync` step from version 3 to 4 (CR-W6-17) adds the status message to the user's presence choice without
/// touching a choice made before it.
@Suite(.scratchDirectory)
struct PresenceStatusMigrationTests {
    /// A presence choice stored by a version-3 build survives the migration to the current version (version 4's step
    /// and every later one): the state and revisions are kept and the new `status` is absent, so the next publish sends
    /// no `status_msg` and leaves the server's message alone.
    @Test func choiceStoredBeforeVersionFourKeepsItsStateWithNoStatus() async throws {
        // Arrange
        let target = try SchemaFixture(
            rootURL: try TestScratch.newFolder(named: "sync"), modules: try AccountSchema.dataCoreModuleSet(), creation: .useExisting)
        try FileManager.default.createDirectory(at: target.store.paths.spill, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: FixtureContent.url(SyncModule.id, .third), to: target.store.paths.store)
        try RawStore.execute(
            "INSERT INTO presence_outbox (id, desired, revision, sent_revision) VALUES (1, 2, 3, 2)", on: target.store)

        // Act
        let writer = try await target.writer()
        _ = try await target.migrator().runPendingSteps(writer: writer, context: SchemaFixture.context, trace: TraceID.random())
        await writer.release()
        let readers = try target.readers()
        let chosen = try await readers.read { snapshot throws(StoreFailure) in try PresenceOutbox.chosen(in: snapshot) }

        // Assert
        #expect(try RawStore.integer("SELECT version FROM schema_module WHERE module = 'sync'", on: target.store) == SyncModule.currentVersion.value)
        #expect(
            try RawStore.integer(
                "SELECT count(*) FROM presence_outbox WHERE desired = 2 AND revision = 3 AND sent_revision = 2 AND status IS NULL",
                on: target.store) == 1)
        #expect(chosen.value == .unavailable)
    }
}
