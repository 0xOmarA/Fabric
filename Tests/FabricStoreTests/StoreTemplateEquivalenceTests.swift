import FabricCore
import FabricSQLite
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Testing

/// Template-cloned account stores (`StoreTemplates`, `AccountStoreFile.adopt`; docs/TESTING.md 2, CR-W13-28): a clone is
/// the store `AccountStoreFile.create` makes for the same modules and identity, with its own identity, and the lease
/// acquires and writes it. Store creation's own tests (`LifecycleTests`) keep the real creation path.
@Suite(.scratchDirectory)
struct StoreTemplateEquivalenceTests {
    /// Everything a created store holds besides its identity (the `sqlite_schema` rows, the file's persistent pragmas,
    /// the module catalog, the meta and ownership rows, the rows of every table and the account directory's entries) is
    /// the same in a clone, and each carries the identity it was given.
    @Test func clonedStoreMatchesACreatedOneInEverythingButItsIdentity() async throws {
        // Arrange
        let modules = try SchemaModuleSet.accountStore([ProbeModule.self])
        let created = try Self.location(named: "created")
        let cloned = try Self.location(named: "cloned")
        let createdID = try StoreID(bytes: Array(1...16))
        let clonedID = try StoreID(bytes: Array(17...32))
        try AccountStoreFile.create(created, identity: createdID, modules: modules, creator: .app)

        // Act
        try await StoreTemplates.createAccountStore(cloned, identity: clonedID, modules: modules, creator: .app)

        // Assert
        let createdFacts = try StoreFileFacts(created)
        let clonedFacts = try StoreFileFacts(cloned)
        #expect(clonedFacts.schema == createdFacts.schema)
        #expect(clonedFacts.pragmas == createdFacts.pragmas)
        #expect(clonedFacts.catalog == createdFacts.catalog)
        #expect(clonedFacts.meta == createdFacts.meta)
        #expect(clonedFacts.ownership == createdFacts.ownership)
        #expect(clonedFacts.rowCounts == createdFacts.rowCounts)
        #expect(clonedFacts.directory == createdFacts.directory)
        #expect(createdFacts.meta == ["lifecycle 2", "commit_seq 0"])
        #expect(createdFacts.storeID == createdID.bytes)
        #expect(clonedFacts.storeID == clonedID.bytes)
    }

    /// Two stores cloned from one template each get a new random identity, and each file holds the identity it was
    /// returned with.
    @Test func storesClonedFromOneTemplateGetDistinctIdentities() async throws {
        // Arrange
        let modules = try SchemaModuleSet.accountStore([ProbeModule.self])
        let first = try Self.location(named: "first")
        let second = try Self.location(named: "second")

        // Act
        let firstID = try await StoreTemplates.createAccountStore(first, modules: modules, creator: .app)
        let secondID = try await StoreTemplates.createAccountStore(second, modules: modules, creator: .app)

        // Assert
        #expect(firstID != secondID)
        #expect(try StoreFileFacts(first).storeID == firstID.bytes)
        #expect(try StoreFileFacts(second).storeID == secondID.bytes)
    }

    /// The lease acquires a clone at generation 1 and its writer commits to it. The test does nothing else, so its
    /// duration in the serial cost report (`scripts/test.sh cost`) is the clone plus lease cost of a fixture.
    @Test func clonedStoreIsAcquiredAtGenerationOneAndWritten() async throws {
        // Arrange
        let fixture = try StoreFixture(rootURL: TestScratch.newFolder(named: "root"), creation: .useExisting)
        _ = try await StoreTemplates.createAccountStore(fixture.store, modules: fixture.modules, creator: .app)

        // Act
        let writer = try await fixture.writer()
        try await writer.insertProbe(label: "first")

        // Assert
        #expect(try await fixture.labels() == ["first"])
        let generation = try await fixture.readers().read { snapshot throws(StoreFailure) in try snapshot.storeMeta() }
        #expect(generation.version.generation == (try OwnershipGeneration(1)))
        #expect(generation.version.commitSeq == (try CommitSeq(1)))
    }

    /// Requests for the same module types and build share one template file; another build or another module type
    /// under the same module ID gets a template of its own, so a clone always has the schema of the modules it was
    /// asked for (`ProbeModule` and `ProbeModuleV2` are both `probe`).
    @Test func templatesAreSharedPerModuleTypesAndBuild() async throws {
        // Arrange
        let version1 = try SchemaModuleSet.accountStore([ProbeModule.self])
        let version2 = try SchemaModuleSet.accountStore([ProbeModuleV2.self])
        let build = try BuildNumber(7_100_001)
        let otherBuild = try BuildNumber(7_100_002)

        let older = try Self.location(named: "older")
        let newer = try Self.location(named: "newer")

        // Act
        let first = try await StoreTemplates.template(modules: version1, build: build)
        let again = try await StoreTemplates.template(modules: version1, build: build)
        let rebuilt = try await StoreTemplates.template(modules: version1, build: otherBuild)
        let upgraded = try await StoreTemplates.template(modules: version2, build: build)
        _ = try await StoreTemplates.createAccountStore(older, modules: version1, creator: .app, build: build)
        _ = try await StoreTemplates.createAccountStore(newer, modules: version2, creator: .app, build: build)

        // Assert
        #expect(first == again)
        #expect(Set([first, rebuilt, upgraded]).count == 3)
        #expect(try StoreFileFacts(older).catalog.filter { $0.hasPrefix("probe ") }.map { $0.prefix(7) } == ["probe 1"])
        #expect(try StoreFileFacts(newer).catalog.filter { $0.hasPrefix("probe ") }.map { $0.prefix(7) } == ["probe 2"])
    }

    /// A file that is not a newly created store (here one that was owned) is refused as a template, so a clone never
    /// carries another store's rows under a new identity, and nothing is put in place.
    @Test func ownedStoreIsRefusedAsATemplate() async throws {
        // Arrange
        let owned = try StoreFixture.fresh()
        _ = try await owned.writer()
        let target = try Self.location(named: "target")
        let identity = try StoreID(bytes: Array(1...16))

        // Act
        let failure = #expect(throws: StoreFailure.self) {
            try AccountStoreFile.adopt(
                template: owned.store.paths.store, as: target, identity: identity, creator: .app,
                build: BuildIdentity.buildNumber)
        }

        // Assert
        #expect(
            failure == .constraint(ConstraintName(kind: .storeInvariant, detail: "the template is not a newly created store")))
        #expect(FileManager.default.fileExists(atPath: target.paths.store.path(percentEncoded: false)) == false)
    }

    /// The store of a fixed account under a new root folder named `label`.
    private static func location(named label: String) throws -> StoreLocation {
        StoreLocation(
            root: FabricPaths(root: try TestScratch.newFolder(named: label)),
            account: try AccountKey("0123456789abcdef0123456789abcdef"))
    }
}

/// What a store file holds, read as text lines on a `query_only` connection (a WAL file without its `-shm` cannot be
/// opened read-only) so two files compare field by field.
struct StoreFileFacts {
    /// `type name tbl_name sql` of every `sqlite_schema` row, by name.
    let schema: [String]
    /// The persistent pragmas: page size, auto-vacuum, journal mode, user version, application ID, encoding.
    let pragmas: [String]
    /// `module version min_reader_build min_writer_build` of every catalog row.
    let catalog: [String]
    /// `store_meta`'s lifecycle and commit counter.
    let meta: [String]
    /// The `ownership` row.
    let ownership: [String]
    /// `table count` for every table.
    let rowCounts: [String]
    /// The store ID.
    let storeID: [UInt8]
    /// The account directory's entries, relative and sorted.
    let directory: [String]

    /// The facts of `store`'s file and directory; the directory is listed before the file is opened.
    init(_ store: StoreLocation) throws {
        let file = store.paths.store
        let folder = file.deletingLastPathComponent()
        directory = try FileManager.default.subpathsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted()
        let connection = try SQLiteConnection(path: file.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        try connection.execute("PRAGMA query_only = 1")
        schema = try Self.lines("SELECT type, name, tbl_name, sql FROM sqlite_schema ORDER BY name", on: connection)
        pragmas = try ["page_size", "auto_vacuum", "journal_mode", "user_version", "application_id", "encoding"].flatMap {
            pragma in try Self.lines("PRAGMA \(pragma)", on: connection).map { value in pragma + " " + value }
        }
        catalog = try Self.lines(
            "SELECT module, version, min_reader_build, min_writer_build FROM schema_module ORDER BY module", on: connection)
        meta = try Self.lines(
            "SELECT 'lifecycle', lifecycle FROM store_meta UNION ALL SELECT 'commit_seq', commit_seq FROM store_meta",
            on: connection)
        ownership = try Self.lines(
            "SELECT generation, holder_role, holder_pid, holder_build, acquired_commit FROM ownership", on: connection)
        let tables = try Self.lines(
            "SELECT name FROM sqlite_schema WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name", on: connection)
        rowCounts = try tables.flatMap { table in
            try Self.lines("SELECT '\(table)', count(*) FROM \"\(table)\"", on: connection)
        }
        storeID = try Self.blob("SELECT store_id FROM store_meta", on: connection)
    }

    /// Every row of `sql`, its columns joined by spaces.
    private static func lines(_ sql: String, on connection: SQLiteConnection) throws -> [String] {
        let statement = try connection.prepareUncached(sql)
        var lines: [String] = []
        while try statement.step() == .row {
            lines.append((0..<statement.columnCount).map { text(statement.column(at: $0)) }.joined(separator: " "))
        }
        return lines
    }

    /// The one blob `sql` returns.
    private static func blob(_ sql: String, on connection: SQLiteConnection) throws -> [UInt8] {
        let statement = try connection.prepareUncached(sql)
        guard try statement.step() == .row, case .blob(let bytes) = statement.column(at: 0) else {
            return []
        }
        return bytes
    }

    /// A value as text.
    private static func text(_ value: SQLiteValue) -> String {
        switch value {
        case .integer(let number): "\(number)"
        case .real(let number): "\(number)"
        case .text(let string): string
        case .blob(let bytes): bytes.map { String($0) }.joined(separator: ",")
        case .null: "NULL"
        }
    }
}
