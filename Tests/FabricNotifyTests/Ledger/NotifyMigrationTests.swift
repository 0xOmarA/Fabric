import FabricCore
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricVoIP
import Testing

/// The `notify` module's step from version 1 to 2 (PN 1.7.1, CR-W7-19 and CR-W7-21): a store created before the
/// decision history and the suppressed rings gains both tables and their indexes exactly as a new store creates them,
/// and its catalog records version 2.
@Suite(.scratchDirectory)
struct NotifyMigrationTests {
    /// A version 1 store migrated by its owner holds the same `notify` objects as a store created at version 2, and
    /// the step reports one step run.
    @Test func versionOneStoreGainsTheHistoryAndIgnoredRingTables() async throws {
        // Arrange
        let old = StoreLocation(root: FabricPaths(root: try TestScratch.newFolder(named: "notify-v1")), account: LedgerFixture.account)
        _ = try AccountStoreFile.create(old, modules: try Self.versionOneModules(), creator: .app)
        let fresh = try await LedgerFixture.make()
        let current = try LedgerFixture.modules()
        let before = try await Self.objects(of: old, modules: try Self.versionOneModules())

        // Act
        let lease = try await FileLeaseAcquirer(modules: current).acquire(old, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: old, lease: lease, registry: .empty, sealing: FixtureKeys(), feed: ChangeFeed())
        let now = ContinuousClock.now
        let outcome = try await writer.runPendingMigrations(current, trace: TraceID.random(), context: CommitContext(attention: .none, now: now, receivedAt: now))
        await writer.release()
        let migrated = try await Self.objects(of: old, modules: current)
        let created = try await fixture(fresh)

        // Assert
        #expect(outcome == .migrated(steps: 1, followUps: []))
        #expect(!before.objects.contains { $0.hasPrefix("table notify_history ") || $0.hasPrefix("table notify_ring_ignored ") })
        #expect(before.version == 1)
        #expect(migrated.version == 2)
        #expect(migrated.objects == created.objects)
        #expect(migrated.objects.contains { $0.hasPrefix("index notify_history_newest ") })
        await fresh.release()
    }

    /// The `notify` objects of a fresh store's fixture.
    private func fixture(_ fixture: LedgerFixture) async throws -> NotifyObjects {
        try await fixture.read { snapshot throws(StoreFailure) in try NotifyObjects.read(in: snapshot) }
    }

    /// DC's and ES's modules with `notify` at version 1.
    static func versionOneModules() throws -> SchemaModuleSet {
        try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [VoIPModule.self, NotifyVersionOne.self])
    }

    /// The `notify` objects of `store`, read through a reader opened with `modules`.
    static func objects(of store: StoreLocation, modules: SchemaModuleSet) async throws -> NotifyObjects {
        let readers = try ReaderPool(store: store, connections: ReaderCount(1), profile: .host, sealing: FixtureKeys())
        return try await readers.read { snapshot throws(StoreFailure) in try NotifyObjects.read(in: snapshot) }.value
    }
}

/// The `notify` module as version 1 created it.
enum NotifyVersionOne: SchemaModule {
    /// `notify`.
    static let id = SchemaModuleID.notify
    /// Version 1.
    static let currentVersion = SchemaVersion.first
    /// Every build.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build.
    static let minWriterBuild = BuildFloor.anyBuild
    /// Version 1's tables.
    static let creation = NotifyModule.versionOne
    /// None.
    static let steps: [MigrationStep] = []
}

/// A store's `notify` schema objects and catalog version.
struct NotifyObjects: Sendable {
    /// `type name sql` of every object whose name starts with `notify_`, sorted.
    let objects: [String]
    /// The catalog's version of `notify`.
    let version: Int64

    /// Reads them in `snapshot`.
    static func read(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> NotifyObjects {
        let objects = try snapshot.query(NotifySchemaQuery.objects, NoBindings()).sorted()
        let version = try snapshot.query(NotifySchemaQuery.version, NoBindings()).first ?? ""
        return NotifyObjects(objects: objects, version: Int64(version) ?? 0)
    }
}

/// Reads the schema table and the catalog.
enum NotifySchemaQuery: StoreQuery {
    /// The `notify_` objects.
    case objects
    /// The catalog's version.
    case version

    /// No parameters.
    typealias Bindings = NoBindings
    /// One line.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .objects: "SELECT type || ' ' || name || ' ' || coalesce(sql, '') FROM sqlite_schema WHERE name LIKE 'notify\\_%' ESCAPE '\\'"
        case .version: "SELECT CAST(version AS TEXT) FROM schema_module WHERE module = 'notify'"
        }
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}
