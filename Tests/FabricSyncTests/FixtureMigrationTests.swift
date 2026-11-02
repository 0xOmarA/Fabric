import FabricCore
import FabricSQLite
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The checked-in fixtures of every released module version (`Tests/FabricStoreTests/Fixtures/`, DC 2.6;
/// C7, C24) migrate to head and read back their samples (`everyFixtureMigratesAndReadsBack`), and no unit of schema
/// work of the migration does work that grows with the store's events (`everyFixtureMigratesInUnitsWhoseStepsDoNotGrowWithTheEvents`,
/// backbone 3.8's 100 ms on a 100,000-event store as counted SQLite steps, docs/TESTING.md rule 4).
///
/// Each fixture's cost stays small, since the tests pay it once per released module version: the grown events carry
/// a 16-byte payload (nothing asserted reads them), the growth appends rows in key order without a durable commit,
/// and the fixtures, each in its own root, migrate side by side.
@Suite(.serialized, .scratchDirectory)
struct FixtureMigrationTests {
    /// The environment value that makes `missingFixturesAreGeneratedOnRequest` write fixtures.
    static let generateVariable = "FABRIC_GENERATE_SCHEMA_FIXTURES"
    /// The growth of the correctness test: 10,000 events, enough for every migration step to work through rows in
    /// more than one place, with payloads no assertion reads, so small enough for a unit test.
    static let correctnessGrowth = FixtureGrowth(events: 10_000, payloadBytes: 16)
    /// The smaller growth the step comparison sets against `correctnessGrowth`: a tenth of its events.
    static let smallGrowth = FixtureGrowth(events: 1_000, payloadBytes: 16)

    /// Every module of this build has a fixture for each of its versions; each account-store fixture, grown to
    /// 10,000 events, migrates to the current versions from the version its catalog records, passes the projection
    /// audit and reads back its samples through this build's readers; the inbox fixture opens and reads back its
    /// command. Weaker oracle for the content (the samples were written by Fabric itself) and for the audit (no DC
    /// projection is registered before W2.5 to W3.4), labelled as DC 20.2 requires.
    @Test func everyFixtureMigratesAndReadsBack() async throws {
        // Arrange
        let missing = FixtureContent.modules.flatMap { module in
            (1...module.current.value).compactMap { version -> String? in
                let url = FixtureContent.url(module.id, try! SchemaVersion(version))
                return FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) ? nil : url.lastPathComponent
            }
        }
        let accountFixtures = Self.accountFixtures()

        // Act
        let results = try await Self.migrateSideBySide(accountFixtures, growth: Self.correctnessGrowth)
        let inboxLines = try await Self.openInboxFixture()

        // Assert
        #expect(missing.isEmpty, "missing fixtures: \(missing)")
        #expect(results.map(\.fixture.description) == accountFixtures.map(\.description))
        for result in results {
            #expect(result.recordedVersion == result.fixture.version.value, "\(result.fixture)")
            #expect(result.state == .readable(.current), "\(result.fixture)")
            #expect(result.auditMismatches == 0, "\(result.fixture)")
            #expect(result.events == Self.correctnessGrowth.events, "\(result.fixture)")
            #expect(result.samples == FixtureSamples.expected(result.fixture.module), "\(result.fixture)")
        }
        #expect(inboxLines == FixtureSamples.expectedInbox)
    }

    /// Each account-store fixture, grown to 1,000 and then to 10,000 events, migrates in the same units, and at most
    /// one unit's SQLite steps grow with the events, by at most 12 steps per added event: the `sync` 4 to 5 step's one
    /// pass over `event` (`SyncModule.steps`), about 8 steps per row. Every other unit runs the same steps at both sizes
    /// within one for a deeper index, as a schema step or a module creation leaves row work to chunked data jobs (backbone
    /// 3.8; DC 2.6). A unit that walked the events twice, or a second unit that walked them at all, fails.
    @Test func everyFixtureMigratesInUnitsWhoseStepsDoNotGrowWithTheEvents() async throws {
        // Arrange
        let accountFixtures = Self.accountFixtures()

        // Act
        let small = try await Self.migrateSideBySide(accountFixtures, growth: Self.smallGrowth)
        let large = try await Self.migrateSideBySide(accountFixtures, growth: Self.correctnessGrowth)

        // Assert
        #expect(small.map(\.fixture.description) == accountFixtures.map(\.description))
        #expect(large.map(\.fixture.description) == accountFixtures.map(\.description))
        for (smaller, larger) in zip(small, large) {
            #expect(smaller.events == Self.smallGrowth.events, "\(smaller.fixture)")
            #expect(larger.events == Self.correctnessGrowth.events, "\(larger.fixture)")
            #expect(smaller.unitSteps.count == larger.unitSteps.count, "\(larger.fixture)")
            let growing = zip(smaller.unitSteps, larger.unitSteps).filter { abs($0 - $1) > 1 }
            #expect(growing.count <= 1, "\(larger.fixture): \(smaller.unitSteps) \(larger.unitSteps)")
            #expect(
                growing.allSatisfy { $1 - $0 <= 12 * (Self.correctnessGrowth.events - Self.smallGrowth.events) },
                "\(larger.fixture): \(smaller.unitSteps) \(larger.unitSteps)")
        }
    }

    /// Every checked-in fixture holds exactly the objects its modules create at the versions its catalog
    /// records (`sqlite_schema` DDL, normalised), so a module's `creation` cannot change under an unchanged
    /// version without the unreleased fixture being regenerated; the fixture of each DC module at this build's
    /// version is among them and judged, every other fixture's own module is judged unless this target cannot
    /// see it or its version is superseded, and no test leaves side files in the folder.
    @Test func everyFixtureSchemaEqualsItsModulesDDL() async throws {
        // Arrange
        let admitted: [FixtureCoverage] = [.judged, .outsideThisTarget, .superseded]
        let currentFixtures = Set(FixtureContent.modules.map { FixtureCase(module: $0.id, version: $0.current).description })

        // Act
        let checks = try await FixtureSchema.checkAll()
        let sideFiles = try FixtureSchema.sideFiles()

        // Assert
        let current = checks.filter { currentFixtures.contains($0.fixture.description) }
        #expect(current.map(\.fixture.description).sorted() == currentFixtures.sorted(), "\(checks)")
        #expect(current.allSatisfy { $0.coverage == .judged }, "\(current)")
        for check in checks {
            #expect(check.drift.isEmpty, "\(check): \(check.drift)")
            #expect(admitted.contains(check.coverage), "\(check)")
        }
        #expect(sideFiles.isEmpty, "side files: \(sideFiles)")
    }

    /// Writes the fixture of every module at this build's version that has none yet; runs only when
    /// `FABRIC_GENERATE_SCHEMA_FIXTURES=1`, and never rewrites an existing (released) fixture.
    @Test(.enabled(if: ProcessInfo.processInfo.environment[FixtureMigrationTests.generateVariable] == "1"))
    func missingFixturesAreGeneratedOnRequest() async throws {
        // Arrange
        let wanted = FixtureContent.modules.filter { module in
            !FileManager.default.fileExists(atPath: FixtureContent.url(module.id, module.current).path(percentEncoded: false))
        }
        try FileManager.default.createDirectory(at: Repository.fixtures, withIntermediateDirectories: true)

        // Act
        for module in wanted {
            try await Self.generate(module)
        }

        // Assert
        #expect(
            FixtureContent.modules.allSatisfy { module in
                FileManager.default.fileExists(atPath: FixtureContent.url(module.id, module.current).path(percentEncoded: false))
            })
    }

    /// Every released version of every module whose fixture is an account store.
    private static func accountFixtures() -> [FixtureCase] {
        FixtureContent.modules.filter { $0.file == .accountStore }.flatMap { module in
            (1...module.current.value).map { FixtureCase(module: module.id, version: try! SchemaVersion($0)) }
        }
    }

    /// Migrates every fixture in a child task of its own (each copy has its own root, store and lease, so nothing
    /// is shared) and returns the results in the order of `fixtures`; a fixture whose result is missing leaves the
    /// list short.
    private static func migrateSideBySide(_ fixtures: [FixtureCase], growth: FixtureGrowth) async throws -> [FixtureResult] {
        try await withThrowingTaskGroup(of: FixtureResult.self) { group in
            for fixture in fixtures {
                group.addTask { try await migrate(fixture, growth: growth) }
            }
            var byFixture: [String: FixtureResult] = [:]
            for try await result in group {
                byFixture[result.fixture.description] = result
            }
            return fixtures.compactMap { byFixture[$0.description] }
        }
    }

    /// Copies one fixture into a fresh root, grows it by `growth`, migrates it and reads it back.
    private static func migrate(_ fixture: FixtureCase, growth: FixtureGrowth) async throws -> FixtureResult {
        let target = try SchemaFixture(
            rootURL: try TestScratch.newFolder(named: "sync"), modules: try AccountSchema.dataCoreModuleSet(), creation: .useExisting)
        try FileManager.default.createDirectory(at: target.store.paths.spill, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: FixtureContent.url(fixture.module, fixture.version), to: target.store.paths.store)
        let recorded = try RawStore.integer(
            "SELECT version FROM schema_module WHERE module = '\(fixture.module.rawValue)'", on: target.store)
        try growth.grow(target.store)
        let writer = try await target.writer()
        let report = try await target.migrator().runPendingSteps(
            writer: writer, context: SchemaFixture.context, trace: TraceID.random())
        await writer.release()
        let readers = try target.readers()
        let audit = try await ProjectionAudit(registry: .empty, readers: readers).audit(
            try FixtureContent.rooms.map { .room(try RoomId($0)) })
        let outcome = try StoreOpening.openReaders(
            target.store, modules: target.modules, connections: try ReaderCount(1), profile: .host, sealing: target.keys)
        return FixtureResult(
            fixture: fixture, recordedVersion: recorded,
            unitSteps: report.applied.map(\.statementSteps),
            state: OpenedStore.summary(outcome), auditMismatches: audit.mismatches.count,
            events: try RawStore.integer("SELECT count(*) FROM event", on: target.store),
            samples: try await FixtureSamples.read(fixture.module, readers: readers))
    }

    /// Opens the inbox fixture with this build's inbox modules and reads its rows.
    private static func openInboxFixture() async throws -> [String] {
        let target = try SchemaFixture(
            rootURL: try TestScratch.newFolder(named: "sync"), modules: try AccountSchema.dataCoreModuleSet(), creation: .useExisting)
        try FileManager.default.createDirectory(at: target.store.paths.directory, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: FixtureContent.url(InboxModule.id, InboxModule.currentVersion), to: target.store.paths.inbox)
        let inbox = try await InboxWriter.open(target.store.paths, profile: .host, sealing: target.keys, modules: .inbox)
        return try await FixtureSamples.inboxLines(inbox)
    }

    /// Generates one module's fixture at this build's version.
    private static func generate(_ module: FixtureModule) async throws {
        let source = try SchemaFixture(rootURL: try TestScratch.newFolder(named: "sync"), modules: try AccountSchema.dataCoreModuleSet())
        switch module.file {
        case .accountStore:
            let writer = try await source.writer()
            try await FixtureSeeding.seed(module.id, writer: writer)
            await writer.release()
            try RawStore.execute("PRAGMA wal_checkpoint(TRUNCATE)", on: source.store)
            try FileManager.default.copyItem(at: source.store.paths.store, to: FixtureContent.url(module.id, module.current))
        case .inbox:
            let inbox = try await InboxWriter.open(source.store.paths, profile: .host, sealing: source.keys, modules: .inbox)
            try await FixtureSeeding.seedInbox(inbox)
            try RawStore.checkpoint(source.store.paths.inbox)
            try FileManager.default.copyItem(at: source.store.paths.inbox, to: FixtureContent.url(module.id, module.current))
        }
    }
}

/// One fixture file.
struct FixtureCase: Sendable, CustomStringConvertible {
    /// The module the fixture is for.
    let module: SchemaModuleID
    /// The version it holds.
    let version: SchemaVersion

    /// `<module>-v<n>`.
    var description: String { "\(module.rawValue)-v\(version.value)" }
}

/// What migrating one fixture found.
struct FixtureResult: Sendable {
    /// The fixture.
    let fixture: FixtureCase
    /// The module's version in the fixture's catalog before migration.
    let recordedVersion: Int64
    /// The SQLite steps of each unit of schema work the migration applied, in order.
    let unitSteps: [Int64]
    /// The store's state for this build afterwards.
    let state: OpenedStore.Summary
    /// Projection audit mismatches.
    let auditMismatches: Int
    /// Events in the store after growth.
    let events: Int64
    /// The sample lines read back.
    let samples: [String]
}

/// How a fixture is grown before it migrates: the events it holds afterwards and the payload of each synthetic event.
struct FixtureGrowth: Sendable {
    /// The events the store holds after growth.
    let events: Int64
    /// The bytes of each synthetic event's `raw` (and its `raw_size`).
    let payloadBytes: Int64

    /// Adds synthetic events until the store holds `events`; the statements are those of `sync` version 1, which
    /// versions 2 to 6 keep for `event` (they add guest, held-room, user-tag, rekey and accepted-token tables, change
    /// only the room list's sort key, add the presence choice's status and index tombstone successors and gaps by
    /// sequence), and a fixture of a later `sync` version needs its own growth statements here.
    ///
    /// The rows take the event numbers after the store's highest and IDs that sort in that order, so every insert
    /// appends to its indexes; the connection commits without syncing (`synchronous = OFF`), since the growth is the
    /// test's setup and the store's writer, opened afterwards, applies its own durability.
    func grow(_ store: StoreLocation) throws {
        let syncVersion = try RawStore.integer("SELECT version FROM schema_module WHERE module = 'sync'", on: store)
        guard (1...6).contains(syncVersion) else {
            throw FixtureGrowthError.unknownSyncVersion(syncVersion)
        }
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
                   randomblob(\(payloadBytes)), \(payloadBytes), 1, 1, 2
            FROM event_ref WHERE event_nid > \(base);
            COMMIT;
            """, on: store)
    }
}

/// Why a fixture could not be grown.
enum FixtureGrowthError: Error {
    /// The fixture's `sync` version has no growth statements yet.
    case unknownSyncVersion(Int64)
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
