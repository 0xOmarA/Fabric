import FabricCore
import FabricE2EE
import FabricSQLite
import FabricStore
import FabricSync
import FabricTestScratch
import Foundation

/// Holds every checked-in fixture's schema to the DDL this build's modules create (DC 2.6, backbone 3.8), so a
/// module whose `creation` changes without a version bump cannot leave two physical shapes under one version.
///
/// A module's `creation` describes its tables at `currentVersion` only, so a fixture is held to it for each
/// module its catalog records at this build's version; once a version is superseded its fixture is frozen and
/// `everyFixtureMigratesAndReadsBack` covers it. Modules this target cannot see (`account`, which FabricSync
/// does not depend on) are left to their owner's tests: a fixture holding one is checked only on the objects
/// of the modules judged here. Every fixture is read through a copy in a temporary folder, so the checked-in
/// files never gain `-wal` or `-shm` side files and are never written.
///
/// ```swift
/// let checks = try await FixtureSchema.checkAll()
/// #expect(checks.allSatisfy { $0.drift.isEmpty })
/// ```
enum FixtureSchema {
    /// Checks every `.sqlite` file of the fixtures folder against this build's modules.
    static func checkAll() async throws -> [FixtureSchemaCheck] {
        let modules = try await ModuleSchemas.build()
        return try fixtureFiles().map { url in try check(url, against: modules) }
    }

    /// The names of the side files (`-wal`, `-shm`, `-journal`) in the fixtures folder; empty while every
    /// test opens fixtures through copies.
    static func sideFiles() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: Repository.fixtures.path(percentEncoded: false))
            .filter { name in ["-wal", "-shm", "-journal"].contains { name.hasSuffix($0) } }
            .sorted()
    }

    /// The fixture databases, by file name.
    private static func fixtureFiles() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: Repository.fixtures, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "sqlite" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Compares one fixture, through a copy, with the objects of the modules its catalog records at this
    /// build's versions.
    private static func check(_ url: URL, against modules: ModuleSchemas) throws -> FixtureSchemaCheck {
        let owner = try FixtureCase(fileName: url.lastPathComponent)
        let copy = try TestScratch.newFolder(named: "sync").appending(path: url.lastPathComponent)
        try FileManager.default.copyItem(at: url, to: copy)
        let catalog = try SchemaObjects.catalog(copy)
        let judged = catalog.compactMap { entry in modules.schema(of: entry.key, at: entry.value) }
        let expected = judged.reduce(into: [String: SchemaObject]()) { objects, module in
            objects.merge(module.objects) { first, _ in first }
        }
        let scope: DriftScope = judged.count == catalog.count ? .wholeFile : .judgedModules
        return FixtureSchemaCheck(
            fixture: owner, coverage: modules.coverage(of: owner, catalog: catalog),
            judged: judged.map(\.id.rawValue).sorted(),
            drift: drift(actual: try SchemaObjects.read(copy), expected: expected, scope: scope))
    }

    /// The differences between a fixture's objects and the expected ones, one line per object.
    private static func drift(actual: [String: SchemaObject], expected: [String: SchemaObject], scope: DriftScope)
        -> [String]
    {
        let missingOrChanged = expected.values.sorted { $0.name < $1.name }.compactMap { want -> String? in
            switch actual[want.name] {
            case .none: "missing \(want)"
            case .some(let have) where have == want: nil
            case .some(let have): "changed \(want): fixture `\(have.ddl ?? "-")`, module `\(want.ddl ?? "-")`"
            }
        }
        let extra =
            switch scope {
            case .wholeFile: actual.values.filter { expected[$0.name] == nil }.map { "extra \($0)" }.sorted()
            case .judgedModules: [String]()
            }
        return missingOrChanged + extra
    }
}

/// What checking one fixture's schema found.
struct FixtureSchemaCheck: Sendable, CustomStringConvertible {
    /// The fixture, from its file name.
    let fixture: FixtureCase
    /// How the module the fixture is named after was covered.
    let coverage: FixtureCoverage
    /// The modules whose objects were compared, by identifier.
    let judged: [String]
    /// One line per missing, changed or (when every module of the file was judged) extra object.
    let drift: [String]

    /// `<module>-v<n>` with its coverage.
    var description: String { "\(fixture) \(coverage)" }
}

/// How a fixture's own module was covered by the schema check.
enum FixtureCoverage: Sendable, Equatable {
    /// Its objects were compared with its `creation`.
    case judged
    /// This target cannot see the module; its owner's tests judge it.
    case outsideThisTarget
    /// The fixture's version is older than this build's, so the module's `creation` no longer describes it.
    case superseded
    /// The fixture's catalog has no row for the module it is named after.
    case missingFromCatalog
    /// The fixture's catalog records another version than its file name.
    case catalogSays(SchemaVersion)
}

/// Whether objects outside the judged modules count as drift.
private enum DriftScope {
    /// Every module of the file was judged, so an object no module creates is drift.
    case wholeFile
    /// Some module of the file was not judged, so its objects are not known here.
    case judgedModules
}

/// The schema objects each module of this build creates in a new file.
///
/// Objects are attributed by creating the account store one module more at a time in registration order (the
/// `schema_module` catalog and `core` first) and taking each step's new objects; the inbox's are those of a
/// new inbox file. EI's module requires the `account` module, which this target cannot link, so the binding table's
/// stand-in is registered before it and judged as nothing: its objects are not FabricAccount's.
struct ModuleSchemas {
    /// Each module's version and objects, by identifier.
    private let modules: [SchemaModuleID: ModuleSchema]

    /// Creates the files and reads their schemas.
    static func build() async throws -> ModuleSchemas {
        let registered: [any SchemaModule.Type] = AccountSchema.dataCoreModules + [BindingStandInModule.self, E2EEModule.self]
        let stores = try (0...registered.count).map { count in
            try SchemaObjects.read(try freshAccountStore(Array(registered.prefix(count))))
        }
        let account = zip([CoreModule.self] + registered, zip([[:]] + stores, stores)).filter { $0.0.id != BindingStandInModule.id }.map {
            module, step in
            ModuleSchema(
                id: module.id, version: module.currentVersion, objects: step.1.filter { step.0[$0.key] == nil })
        }
        let inbox = ModuleSchema(
            id: InboxModule.id, version: InboxModule.currentVersion, objects: try SchemaObjects.read(try await freshInbox()))
        return ModuleSchemas(
            modules: Dictionary(uniqueKeysWithValues: (account + [inbox]).map { ($0.id, $0) }))
    }

    /// The objects `module` creates when `version` is this build's version of it.
    func schema(of module: SchemaModuleID, at version: SchemaVersion) -> ModuleSchema? {
        modules[module].flatMap { $0.version == version ? $0 : nil }
    }

    /// How `fixture`'s own module is covered, given the fixture's catalog.
    func coverage(of fixture: FixtureCase, catalog: [SchemaModuleID: SchemaVersion]) -> FixtureCoverage {
        switch (catalog[fixture.module], modules[fixture.module]) {
        case (.none, _): .missingFromCatalog
        case (.some(let recorded), _) where recorded != fixture.version: .catalogSays(recorded)
        case (.some, .none): .outsideThisTarget
        case (.some(let recorded), .some(let module)): recorded == module.version ? .judged : .superseded
        }
    }

    /// A new account store of `modules` (after `core`), returned as its database file.
    private static func freshAccountStore(_ modules: [any SchemaModule.Type]) throws -> URL {
        try SchemaFixture(rootURL: try TestScratch.newFolder(named: "sync"), modules: try SchemaModuleSet.accountStore(modules))
            .store.paths.store
    }

    /// A new inbox file, returned as its database file.
    private static func freshInbox() async throws -> URL {
        let target = try SchemaFixture(
            rootURL: try TestScratch.newFolder(named: "sync"), modules: try AccountSchema.dataCoreModuleSet(), creation: .useExisting)
        try FileManager.default.createDirectory(at: target.store.paths.directory, withIntermediateDirectories: true)
        _ = try await InboxWriter.open(target.store.paths, profile: .host, sealing: target.keys, modules: .inbox)
        return target.store.paths.inbox
    }
}

/// The objects one module creates at its current version.
struct ModuleSchema: Sendable {
    /// The module.
    let id: SchemaModuleID
    /// This build's version of it.
    let version: SchemaVersion
    /// Its objects by name.
    let objects: [String: SchemaObject]
}

/// One row of `sqlite_schema`, without its root page.
struct SchemaObject: Sendable, Hashable, CustomStringConvertible {
    /// `table`, `index`, `trigger` or `view`.
    let type: String
    /// The object's name.
    let name: String
    /// The table it belongs to.
    let table: String
    /// Its normalised DDL; absent for the indexes SQLite creates for `UNIQUE` and `PRIMARY KEY` constraints.
    let ddl: String?

    /// `<type> <name>`.
    var description: String { "\(type) \(name)" }
}

/// Plain reads of a database file's schema and catalog.
enum SchemaObjects {
    /// Every object of the file at `url`, by name.
    static func read(_ url: URL) throws -> [String: SchemaObject] {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        let statement = try connection.prepareUncached("SELECT type, name, tbl_name, sql FROM sqlite_schema")
        var objects: [String: SchemaObject] = [:]
        while try statement.step() == .row {
            guard case .text(let type) = statement.column(at: 0), case .text(let name) = statement.column(at: 1),
                case .text(let table) = statement.column(at: 2)
            else {
                throw SchemaObjectsError.malformedRow(url.lastPathComponent)
            }
            let ddl: String? =
                switch statement.column(at: 3) {
                case .text(let sql): DDLText.normalised(sql)
                case .null: nil
                case .integer, .real, .blob: throw SchemaObjectsError.malformedRow(url.lastPathComponent)
                }
            objects[name] = SchemaObject(type: type, name: name, table: table, ddl: ddl)
        }
        return objects
    }

    /// The file's `schema_module` catalog: each module's version.
    static func catalog(_ url: URL) throws -> [SchemaModuleID: SchemaVersion] {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        let statement = try connection.prepareUncached("SELECT module, version FROM schema_module")
        var catalog: [SchemaModuleID: SchemaVersion] = [:]
        while try statement.step() == .row {
            guard case .text(let module) = statement.column(at: 0), case .integer(let version) = statement.column(at: 1) else {
                throw SchemaObjectsError.malformedRow(url.lastPathComponent)
            }
            catalog[SchemaModuleID(module)] = try SchemaVersion(version)
        }
        return catalog
    }
}

/// Why a schema could not be read.
enum SchemaObjectsError: Error {
    /// A `sqlite_schema` or `schema_module` row of the named file has an unexpected column type.
    case malformedRow(String)
    /// A fixture file name is not `<module>-v<n>.sqlite`.
    case unnamedFixture(String)
}

/// DDL text compared by meaning rather than layout.
enum DDLText {
    /// `sql` without `--` comments and with whitespace collapsed, so reflowing a module's DDL or rewording
    /// its comments is not drift; a `--` inside a quoted literal or identifier is kept.
    static func normalised(_ sql: String) -> String {
        sql.split(separator: "\n", omittingEmptySubsequences: false).map(withoutComment).joined(separator: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacing("( ", with: "(").replacing(" )", with: ")").replacing(" ,", with: ",")
    }

    /// One line up to its `--` comment.
    private static func withoutComment(_ line: Substring) -> Substring {
        var quote: Character?
        var previous: Character?
        for (index, character) in zip(line.indices, line) {
            switch (quote, character) {
            case (.none, "'"), (.none, "\""):
                quote = character
            case (.some(let open), _) where open == character:
                quote = nil
            case (.none, "-") where previous == "-":
                return line[..<line.index(before: index)]
            case (.none, _), (.some, _):
                break
            }
            previous = character
        }
        return line
    }
}

extension FixtureCase {
    /// The fixture a file named `<module>-v<n>.sqlite` holds.
    init(fileName: String) throws {
        let stem = fileName.replacing(".sqlite", with: "")
        guard let marker = stem.ranges(of: "-v").last, let number = Int64(stem[marker.upperBound...]) else {
            throw SchemaObjectsError.unnamedFixture(fileName)
        }
        self.init(module: SchemaModuleID(String(stem[..<marker.lowerBound])), version: try SchemaVersion(number))
    }
}
