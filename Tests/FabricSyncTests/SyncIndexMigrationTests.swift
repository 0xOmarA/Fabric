import FabricCore
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The `sync` steps from version 5 to 6 and from 6 to 7 (Law 11, DC 10.5, 11.4, 17): a store an older build wrote gains
/// the indexes that let the room list seek the predecessors of a changed room, the counts the gaps of one sequence and
/// the own-join term the user's own member events, so its commits stop reading a row per stored room or item as soon as
/// it is migrated, not only once it is recreated.
@Suite(.scratchDirectory)
struct SyncIndexMigrationTests {
    /// Even when a call listener has no matching events for a long time, the next read should only visit
    /// live candidates. Include catch-up traffic and exclude paginated history, ordinary text and lookalike types.
    @Test func upgradingIndexesOnlyLiveCallCandidates() async throws {
        // Arrange
        let target = try Self.copy(of: .nineteenth)
        let read = """
            SELECT event_nid FROM event
            WHERE event_nid > 10000 AND first_arrival IN (1, 2)
              AND ((type >= 'm.call.' AND type < 'm.call/') OR type = 'm.room.encrypted' OR type = 'm.room.member')
            ORDER BY event_nid LIMIT 128
            """
        try RawStore.execute(
            """
            WITH rows(nid, kind, arrival) AS (VALUES
                (10001, 'm.room.message', 1), (10002, 'm.room.encrypted', 2), (10003, 'm.room.member', 1),
                (10004, 'm.call.invite', 3), (10005, 'm.call.answer', 1), (10006, 'm.callback', 1))
            INSERT INTO event(event_nid, room_nid, sender_nid, type, origin_ts, decode, redaction, raw, raw_size,
                              first_arrival, first_commit, timeline_entry)
            SELECT nid, 1, 1, kind, 0, 1, 1, x'7b7d', 2, arrival, 1, 2 FROM rows;
            """, on: target.store)
        let values = "SELECT CAST(event_nid AS TEXT) FROM (\(read))"
        let before = try RawStore.texts(values, on: target.store)

        // Act
        let writer = try await target.writer()
        _ = try await target.migrator().runPendingSteps(writer: writer, context: SchemaFixture.context, trace: TraceID.random())
        await writer.release()
        let after = try RawStore.texts(values, on: target.store)
        let plan = try RawStore.texts("EXPLAIN QUERY PLAN " + read, on: target.store, column: 3)

        // Assert
        #expect(before == ["10002", "10003", "10005"])
        #expect(after == before)
        #expect(plan.contains { $0.contains("INDEX event_live_call") })
        #expect(!plan.contains { $0.contains("TEMP B-TREE") })
    }

    /// The version-5 fixture has none of the three indexes; the run applies `sync`'s steps from 5 to its current
    /// version, and every module the fixture recorded below its current version moves up one step per unit, from its
    /// recorded version to the one the catalog holds afterwards, so a step any module adds later is checked here
    /// without a list to edit; afterwards `work`, `sync` and `search` are at their current versions and the store holds
    /// all three, with the definitions a new store creates. Each step's statements, applied alone to another copy, build
    /// exactly their own indexes: the step from 5 the successor and gap indexes and not the own member one, the step
    /// from 6 the own member index alone, so the one unit of the upgrade that reads every event (DC 17) carries nothing
    /// else and nothing else carries it. The version-6 fixture holds the first two and not the third.
    @Test func versionFiveStoreGainsTheSuccessorGapAndOwnMemberIndexes() async throws {
        // Arrange
        let target = try Self.copy(of: .fifth)
        let stepwise = try Self.copy(of: .fifth)
        let indexes = """
            SELECT count(*) FROM sqlite_schema
            WHERE type = 'index' AND name IN ('room_summary_successor', 'timeline_gap_sequence', 'event_member_key')
            """
        let before = try RawStore.integer(indexes, on: target.store)
        let recorded = try RawStore.moduleVersions(on: target.store)
        let sixCopy = try TestScratch.newFolder(named: "sync").appending(path: "sync-v6.sqlite")
        try FileManager.default.copyItem(at: FixtureContent.url(SyncModule.id, .sixth), to: sixCopy)
        let versionSix = try SchemaObjects.read(sixCopy)
        let built = Set(["room_summary_successor", "timeline_gap_sequence", "event_member_key"])

        // Act
        let writer = try await target.writer()
        let report = try await target.migrator().runPendingSteps(writer: writer, context: SchemaFixture.context, trace: TraceID.random())
        await writer.release()
        let after = try SchemaObjects.read(target.store.paths.store)
        let reached = try RawStore.moduleVersions(on: target.store)
        let fromFive = try Self.indexes(afterApplying: .fifth, to: stepwise).intersection(built)
        let fromSix = try Self.indexes(afterApplying: .sixth, to: stepwise).intersection(built).subtracting(fromFive)

        // Assert
        #expect(before == 0)
        #expect(Self.stepsPerModule(report) == Self.chains(from: recorded, to: reached))
        #expect(
            [WorkModule.id, SearchModule.id].map { reached[$0.rawValue] } == [WorkModule.currentVersion.value, SearchModule.currentVersion.value])
        #expect(
            report.applied.filter { $0.module == SyncModule.id }.map(\.kind)
                == SyncModule.steps.filter { $0.from >= .fifth }.map { AppliedSchemaWorkKind.stepped(from: $0.from, $0.followUp) })
        #expect(fromFive == ["room_summary_successor", "timeline_gap_sequence"])
        #expect(fromSix == ["event_member_key"])
        #expect(SyncModule.steps.first { $0.from == .sixth }?.statements.count == 1)
        #expect(versionSix["room_summary_successor"] != nil && versionSix["timeline_gap_sequence"] != nil)
        #expect(versionSix["event_member_key"] == nil)
        #expect(try RawStore.integer("SELECT version FROM schema_module WHERE module = 'sync'", on: target.store) == SyncModule.currentVersion.value)
        #expect(after["room_summary_successor"]?.ddl == DDLText.normalised("CREATE INDEX room_summary_successor ON room_summary (successor_nid) WHERE successor_nid IS NOT NULL"))
        #expect(after["timeline_gap_sequence"]?.ddl == DDLText.normalised("CREATE INDEX timeline_gap_sequence ON timeline_gap (sequence_id)"))
        #expect(
            after["event_member_key"]?.ddl
                == DDLText.normalised("CREATE INDEX event_member_key ON event (room_nid, state_key) WHERE type = 'm.room.member'"))
    }

    /// A copy of a released sync fixture in a store folder of its own.
    private static func copy(of version: SchemaVersion) throws -> SchemaFixture {
        let fixture = try SchemaFixture(
            rootURL: try TestScratch.newFolder(named: "sync"), modules: try AccountSchema.dataCoreModuleSet(), creation: .useExisting)
        try FileManager.default.createDirectory(at: fixture.store.paths.spill, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: FixtureContent.url(SyncModule.id, version), to: fixture.store.paths.store)
        return fixture
    }

    /// The `from` versions of each module's applied steps, in the order they ran; a module created by the run maps to
    /// version 0 so it cannot pass as a step.
    private static func stepsPerModule(_ report: MigrationReport) -> [String: [Int64]] {
        report.applied.reduce(into: [:]) { steps, unit in
            switch unit.kind {
            case .stepped(let from, _): steps[unit.module.rawValue, default: []].append(from.value)
            case .created: steps[unit.module.rawValue, default: []].append(0)
            }
        }
    }

    /// One step per version from each module's recorded version up to the version it reached, for every module that
    /// moved; a module the store did not record is created, one unit marked 0.
    private static func chains(from recorded: [String: Int64], to reached: [String: Int64]) -> [String: [Int64]] {
        reached.reduce(into: [:]) { chains, module in
            guard let start = recorded[module.key] else {
                chains[module.key] = [0]
                return
            }
            if module.value > start {
                chains[module.key] = Array(start..<module.value)
            }
        }
    }

    /// The index names of `fixture`'s store after running the statements of `SyncModule`'s step from `version` on it.
    private static func indexes(afterApplying version: SchemaVersion, to fixture: SchemaFixture) throws -> Set<String> {
        let step = try #require(SyncModule.steps.first { $0.from == version })
        for statement in step.statements {
            try RawStore.execute(statement.description, on: fixture.store)
        }
        return Set(try SchemaObjects.read(fixture.store.paths.store).filter { $0.value.type == "index" }.keys)
    }
}
