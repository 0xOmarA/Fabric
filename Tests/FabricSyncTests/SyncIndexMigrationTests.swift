import FabricCore
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The `sync` step from version 5 to 6 (Law 11, DC 10.5, 11.4): a store an older build wrote gains the indexes that let
/// the room list seek the predecessors of a changed room, the counts the gaps of one sequence and the own-join term the
/// user's own member events, so its commits stop reading a row per stored room or item as soon as it is migrated, not
/// only once it is recreated.
@Suite(.scratchDirectory)
struct SyncIndexMigrationTests {
    /// The version-5 fixture has none of the three indexes; after its pending steps run, the store is at the current
    /// version and holds all three, with the definitions a new store creates.
    @Test func versionFiveStoreGainsTheSuccessorGapAndOwnMemberIndexes() async throws {
        // Arrange
        let target = try SchemaFixture(
            rootURL: try TestScratch.newFolder(named: "sync"), modules: try AccountSchema.dataCoreModuleSet(), creation: .useExisting)
        try FileManager.default.createDirectory(at: target.store.paths.spill, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: FixtureContent.url(SyncModule.id, .fifth), to: target.store.paths.store)
        let indexes = """
            SELECT count(*) FROM sqlite_schema
            WHERE type = 'index' AND name IN ('room_summary_successor', 'timeline_gap_sequence', 'event_member_key')
            """
        let before = try RawStore.integer(indexes, on: target.store)

        // Act
        let writer = try await target.writer()
        _ = try await target.migrator().runPendingSteps(writer: writer, context: SchemaFixture.context, trace: TraceID.random())
        await writer.release()
        let after = try SchemaObjects.read(target.store.paths.store)

        // Assert
        #expect(before == 0)
        #expect(try RawStore.integer("SELECT version FROM schema_module WHERE module = 'sync'", on: target.store) == SyncModule.currentVersion.value)
        #expect(after["room_summary_successor"]?.ddl == DDLText.normalised("CREATE INDEX room_summary_successor ON room_summary (successor_nid) WHERE successor_nid IS NOT NULL"))
        #expect(after["timeline_gap_sequence"]?.ddl == DDLText.normalised("CREATE INDEX timeline_gap_sequence ON timeline_gap (sequence_id)"))
        #expect(
            after["event_member_key"]?.ddl
                == DDLText.normalised("CREATE INDEX event_member_key ON event (room_nid, state_key) WHERE type = 'm.room.member'"))
    }
}
