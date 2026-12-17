import FabricCore
import FabricE2EE
import FabricSQLite
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Testing

/// Migrate immutable stores written by older builds. A new store with today's schema is the
/// comparison, never a second copy written by this same test.
@Suite(.scratchDirectory)
struct FixtureMigrationTests {
    static let stores: [FixtureCase] = {
        let archives: [(SchemaModuleID, Int64)] = [(.core, 1), (.dataCore, 1), (SchemaModuleID("work"), 5), (.sync, 20), (.search, 3)]
        return archives.flatMap { module, last in
            (1...last).map { FixtureCase(module: module, version: try! SchemaVersion($0)) }
        }
    }()

    @Test(arguments: stores)
    func migrateAndReadBack(_ fixture: FixtureCase) async throws {
        let target = try Self.copy(fixture)
        let recorded = try RawStore.integer(
            "SELECT version FROM schema_module WHERE module = '\(fixture.module.rawValue)'", on: target.store)
        #expect(recorded == fixture.version.value)
        let events = try RawStore.integer("SELECT count(*) FROM event", on: target.store)
        _ = try await Self.migrate(target)

        let fresh = try SchemaFixture.fresh()
        let expected = try SchemaObjects.read(fresh.store.paths.store)
        let migrated = try SchemaObjects.read(target.store.paths.store)
        let drift = Set(expected.keys).union(migrated.keys).filter { expected[$0] != migrated[$0] }
        #expect(drift.isEmpty, "\(fixture): \(drift.sorted())")
        #expect(try RawStore.moduleVersions(on: target.store) == RawStore.moduleVersions(on: fresh.store))
        #expect(try RawStore.integer("SELECT count(*) FROM event", on: target.store) == events)
        let readers = try target.readers()
        let samples = try await FixtureSamples.read(fixture.module, readers: readers)
        #expect(samples == FixtureSamples.expected(fixture.module, fixture.version))

        if fixture.module == .sync, fixture.version == .fifth {
            let registry = try ProjectionRegistry([UnreadCounts(account: FixtureContent.account, plaintext: NoDecryptedPayloads())])
            let audit = try await ProjectionAudit(registry: registry, readers: readers).audit(
                try FixtureContent.rooms.map { .room(try RoomId($0)) })
            #expect(audit.mismatches.isEmpty)
            #expect(try RawStore.integer("SELECT count(*) FROM room_unread WHERE certainty & 1 = 1 AND certainty >> 32 = 0", on: target.store) == 2)
        }
    }

    @Test func inboxCommandsSurviveUpgrade() async throws {
        let lines = try await Self.openInboxFixture(.second)
        #expect(lines == FixtureSamples.expectedInbox)
    }

    /// The oldest sync store traverses every step. Index creation and the invite-token
    /// backfill take a single pass over events. No other step should scan history.
    @Test func upgradeCostForLargeHistories() async throws {
        func measured(_ events: Int64) async throws -> [AppliedSchemaWork] {
            let target = try Self.copy(FixtureCase(module: .sync, version: .first))
            try Self.grow(target.store, to: events)
            let report = try await Self.migrate(target)
            #expect(try RawStore.integer("SELECT count(*) FROM event", on: target.store) == events)
            return report
        }

        let small = try await measured(1_000)
        let large = try await measured(10_000)
        #expect(small.count == large.count)
        for (before, after) in zip(small, large) {
            #expect(before.module == after.module && before.kind == after.kind)
            let perEvent: Int64
            switch (after.module, after.kind) {
            case (.sync, .stepped(from: .fourth)), (.sync, .stepped(from: .nineteenth)): perEvent = 12
            case (.sync, .stepped(from: .sixth)): perEvent = 4
            case (.sync, .stepped(from: .fifteenth)): perEvent = 10
            default: perEvent = 0
            }
            #expect(abs(after.statementSteps - before.statementSteps) <= max(1, perEvent * 9_000), "\(after.module) \(after.kind)")
        }
    }

    private static func copy(_ fixture: FixtureCase) throws -> SchemaFixture {
        let target = try SchemaFixture(
            rootURL: TestScratch.newFolder(named: "sync"), modules: AccountSchema.dataCoreModuleSet(), creation: .useExisting)
        try FileManager.default.createDirectory(at: target.store.paths.spill, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: FixtureContent.url(fixture.module, fixture.version), to: target.store.paths.store)
        return target
    }

    private static func migrate(_ target: SchemaFixture) async throws -> [AppliedSchemaWork] {
        let writer = try await target.writer()
        let report = try await writer.runPendingMigrations(target.modules, trace: .random(), context: SchemaFixture.context)
        await writer.release()
        return report
    }

    private static func grow(_ store: StoreLocation, to events: Int64) throws {
        let missing = events - (try RawStore.integer("SELECT count(*) FROM event", on: store))
        guard missing > 0 else {
            return
        }
        let base = try RawStore.integer("SELECT coalesce(max(event_nid), 0) FROM event_ref", on: store)
        try RawStore.execute(
            """
            PRAGMA synchronous = OFF;
            BEGIN;
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < \(missing))
            INSERT INTO event_ref (event_nid, event_id, room_nid) SELECT \(base) + i, printf('$grown%09d', i), 1 FROM n;
            INSERT INTO event (event_nid, room_nid, sender_nid, type, state_key, origin_ts, decode, redaction,
                               redacted_by, raw, raw_size, first_arrival, first_commit, timeline_entry)
            SELECT event_nid, 1, 1, 'm.room.message', NULL, 1700000000000 + event_nid, 1, 1, NULL,
                   randomblob(16), 16, 1, 1, 2
            FROM event_ref WHERE event_nid > \(base);
            COMMIT;
            """, on: store)
    }

    /// Opens the inbox fixture of `version` with this build's inbox modules (migrating it) and reads its rows.
    static func openInboxFixture(_ version: SchemaVersion) async throws -> [String] {
        let target = try SchemaFixture(
            rootURL: try TestScratch.newFolder(named: "sync"), modules: try AccountSchema.dataCoreModuleSet(), creation: .useExisting)
        try FileManager.default.createDirectory(at: target.store.paths.directory, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: FixtureContent.url(InboxModule.id, version), to: target.store.paths.inbox)
        let inbox = try await InboxWriter.open(target.store.paths, profile: .host, sealing: target.keys, modules: .inbox)
        return try await FixtureSamples.inboxLines(inbox)
    }
}

/// One fixture file.
struct FixtureCase: Sendable, CustomStringConvertible {
    let module: SchemaModuleID
    /// The version it holds.
    let version: SchemaVersion

    /// `<module>-v<n>`.
    var description: String { "\(module.rawValue)-v\(version.value)" }
}

extension RawStore {
    /// The integer a one-row query returns, on a plain connection.
    static func integer(_ sql: String, on store: StoreLocation) throws -> Int64 {
        let connection = try SQLiteConnection(path: store.paths.store.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        let statement = try connection.prepareUncached(sql)
        guard try statement.step() == .row, case .integer(let value) = statement.column(at: 0) else {
            throw RawStoreError.noInteger(sql)
        }
        return value
    }

    /// Every module's version in the store's catalog (`schema_module`), on a plain connection.
    static func moduleVersions(on store: StoreLocation) throws -> [String: Int64] {
        let connection = try SQLiteConnection(path: store.paths.store.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        let statement = try connection.prepareUncached("SELECT module, version FROM schema_module")
        var versions: [String: Int64] = [:]
        while try statement.step() == .row {
            guard case .text(let module) = statement.column(at: 0), case .integer(let version) = statement.column(at: 1) else {
                throw RawStoreError.noInteger("SELECT module, version FROM schema_module")
            }
            versions[module] = version
        }
        return versions
    }

    /// Checkpoints and truncates the WAL of any database file.
    static func checkpoint(_ url: URL) throws {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        try connection.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    }
}

/// Why a raw read failed.
enum RawStoreError: Error {
    /// The query returned no integer.
    case noInteger(String)
}
