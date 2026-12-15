import FabricCore
import FabricProtocol
import FabricSQLite
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// Sync version 3's room-list migration (DC 2.6, 10.5): a store an older build wrote holds 25-byte sort keys without
/// the tag order; the schema step gives every key the new layout at once, and `RoomListRekeyJob` then writes each
/// listed room again with its tag's `order` and its user tags.
@Suite(.serialized, .scratchDirectory)
struct RoomListRekeyMigrationTests {
    @Test func sidebarIndexIsBackfilledBeforeTheFirstReadAndSurvivesAReopen() async throws {
        let target = try SchemaFixture(
            rootURL: TestScratch.newFolder(named: "sidebar-upgrade"), modules: AccountSchema.dataCoreModuleSet(), creation: .useExisting)
        try FileManager.default.createDirectory(at: target.store.paths.spill, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: FixtureContent.url(.sync, .eighteenth), to: target.store.paths.store)
        try RawStore.execute(
            """
            UPDATE room_summary SET display_name = CAST('{"named":"Room 10"}' AS BLOB) WHERE room_nid = 1;
            UPDATE room_summary SET display_name = CAST('{"named":"room 2"}' AS BLOB) WHERE room_nid = 2;
            UPDATE room_list_entry SET section = 3, sort_key = x'0302' WHERE room_nid = 2;
            UPDATE room_list_entry SET section = 3, sort_key = x'0301' WHERE room_nid = 1;
            """, on: target.store)
        let writer = try await target.writer()
        let first = try await target.migrator().runPendingSteps(writer: writer, context: SchemaFixture.context, trace: TraceID.random())
        await writer.release()
        let reopened = try await target.writer()
        let second = try await target.migrator().runPendingSteps(writer: reopened, context: SchemaFixture.context, trace: TraceID.random())
        await reopened.release()

        let pageSQL = """
            SELECT r.room_id FROM room_list_entry AS e
            JOIN room_ref AS r ON r.room_nid = e.room_nid ORDER BY e.sidebar_order LIMIT 1
            """
        let steps = SyncModule.steps.filter { $0.from >= .eighteenth }.count
        #expect(first.outcome == .migrated(steps: steps, followUps: []))
        #expect(second.outcome == .upToDate)
        #expect(try await Self.listedRooms(target) == ["!alpha:fixture.example", "!beta:fixture.example"])
        #expect(try RawStore.texts(pageSQL, on: target.store) == ["!beta:fixture.example"])
        let plan = try RawStore.texts("EXPLAIN QUERY PLAN " + pageSQL, on: target.store, column: 3)
        #expect(plan.contains { $0.contains("INDEX room_list_sidebar_order") })
        #expect(!plan.contains { $0.contains("TEMP B-TREE") })
    }

    /// The checked-in `sync` version 2 store, with two joined favourites whose old keys list Beta (newer activity)
    /// before Alpha although Alpha's `order` is 0.1 and Beta's 0.9: after the step every key has 34 bytes and both
    /// rooms are named for the rekey; after the job Alpha comes first, its user tag `u.work` is indexed, and nothing is
    /// left to rekey.
    @Test func sortKeysOfAVersionTwoStoreAreRewrittenWithTheTagOrder() async throws {
        // Arrange
        let target = try SchemaFixture(
            rootURL: try TestScratch.newFolder(named: "sync"), modules: try AccountSchema.dataCoreModuleSet(), creation: .useExisting)
        try FileManager.default.createDirectory(at: target.store.paths.spill, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: FixtureContent.url(.sync, .second), to: target.store.paths.store)
        try RawStore.execute(
            """
            UPDATE room_meta SET own_membership = 1;
            UPDATE room_summary SET bump_commit = 2, bump_ts = 1700000000000 + room_nid * 1000;
            UPDATE room_summary SET tags = CAST('[{"name":"m.favourite","order":0.1},{"name":"u.work"}]' AS BLOB) WHERE room_nid = 1;
            UPDATE room_summary SET tags = CAST('[{"name":"m.favourite","order":0.9}]' AS BLOB) WHERE room_nid = 2;
            DELETE FROM room_list_entry;
            INSERT INTO room_list_entry VALUES (1, 2, x'\(Self.oldKey(room: 1))'), (2, 2, x'\(Self.oldKey(room: 2))');
            """, on: target.store)
        let before = try await Self.listedRooms(target)
        let writer = try await target.writer()

        // Act
        _ = try await target.migrator().runPendingSteps(writer: writer, context: SchemaFixture.context, trace: TraceID.random())
        let stepped = try RoomListRekeyState.read(target.store)
        let afterStep = try await Self.listedRooms(target)
        var jobs = DeferredJobRegistry()
        try jobs.register(RoomListRekeyJob())
        let drained = try await JobDrain(writer: writer, readers: try target.readers(), jobs: jobs, role: .app, time: ManualTimeSource().timeSource).drainAvailable()
        await writer.release()
        let rekeyed = try RoomListRekeyState.read(target.store)
        let afterJob = try await Self.listedRooms(target)
        let tags = try await target.readers().read { snapshot throws(StoreFailure) in try UserTagReads.tags(in: snapshot) }.value

        // Assert
        #expect(before == ["!beta:fixture.example", "!alpha:fixture.example"])
        #expect(stepped == RoomListRekeyState(keyLengths: [34], pending: 2))
        #expect(afterStep == before)
        #expect(drained.chunks.count == 1)
        #expect(rekeyed == RoomListRekeyState(keyLengths: [34], pending: 0))
        #expect(afterJob == ["!alpha:fixture.example", "!beta:fixture.example"])
        #expect(tags.map(\.displayName) == ["work"])
    }

    /// The 25-byte key an older build wrote for a favourite with commit 2 and the fixture's timestamp, as hex.
    private static func oldKey(room: Int64) -> String {
        let timestamp = 1_700_000_000_000 + room * 1_000
        let bytes = [UInt8(2)] + bigEndian(UInt64.max - 2) + bigEndian(UInt64.max - UInt64(timestamp)) + bigEndian(UInt64(room))
        return bytes.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }

    /// Eight big-endian bytes.
    private static func bigEndian(_ value: UInt64) -> [UInt8] {
        (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
    }

    /// The listed room IDs in `sort_key` order, read with a plain connection.
    private static func listedRooms(_ target: SchemaFixture) async throws -> [String] {
        try RawStore.texts(
            "SELECT r.room_id FROM room_list_entry AS e JOIN room_ref AS r ON r.room_nid = e.room_nid ORDER BY e.sort_key", on: target.store)
    }
}

/// The distinct stored key lengths and the rooms still named for the rekey.
private struct RoomListRekeyState: Equatable {
    /// The distinct lengths of `room_list_entry.sort_key`, ascending.
    let keyLengths: [Int64]
    /// The rows of `room_list_rekey`.
    let pending: Int64

    /// Reads both with a plain connection.
    static func read(_ store: StoreLocation) throws -> RoomListRekeyState {
        RoomListRekeyState(
            keyLengths: try RawStore.texts("SELECT DISTINCT length(sort_key) FROM room_list_entry ORDER BY 1", on: store).compactMap { Int64($0) },
            pending: try RawStore.integer("SELECT count(*) FROM room_list_rekey", on: store))
    }
}

extension RawStore {
    /// The first column of every row of `sql`, integers and text as text, on a plain connection.
    static func texts(_ sql: String, on store: StoreLocation, column: Int32 = 0) throws -> [String] {
        let connection = try SQLiteConnection(path: store.paths.store.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        let statement = try connection.prepareUncached(sql)
        var values: [String] = []
        while try statement.step() == .row {
            switch statement.column(at: column) {
            case .integer(let value): values.append(String(value))
            case .text(let value): values.append(value)
            default: values.append("?")
            }
        }
        return values
    }
}
