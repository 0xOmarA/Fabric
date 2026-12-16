internal import FabricCore
internal import FabricSQLite

/// The validated set of schema modules a build registers for one file (backbone 3.8, DC 2.6).
///
/// Validation makes a malformed module list a startup failure instead of a half-migrated file: identifiers
/// are unique, every module's steps lead from version 1 to its `currentVersion` one version at a time, and every
/// module its `requires` names is registered before it, by identifier (so a test's stand-in under the same identifier
/// satisfies it).
package struct SchemaModuleSet: Sendable {
    /// The modules, in registration order (creation order for a new file).
    let modules: [any SchemaModule.Type]

    /// Include earlier steps so an interrupted job is still registered on the next launch.
    package var backfills: [any DataMigration] {
        modules.flatMap { $0.steps.compactMap(\.backfill) }
    }

    /// Validates `modules`.
    package init(_ modules: [any SchemaModule.Type]) throws(SchemaModuleSetError) {
        var seen: Set<SchemaModuleID> = []
        for module in modules {
            if let missing = module.requires.first(where: { !seen.contains($0) }) {
                throw .requiredModuleMissing(module.id, requires: missing)
            }
            guard seen.insert(module.id).inserted else {
                throw .duplicateModule(module.id)
            }
            guard module.steps.count == Int(module.currentVersion.value) - 1 else {
                throw .stepsDoNotReachCurrentVersion(module.id)
            }
            for (offset, step) in module.steps.enumerated() where step.from.value != Int64(offset) + 1 {
                throw .stepOutOfOrder(module.id, position: offset)
            }
        }
        self.modules = modules
    }

    /// No module: for a check of an additive file, which only its floors decide (`StoreFileAccess`).
    package static let empty = SchemaModuleSet(validated: [])

    /// A set whose order and steps need no check.
    private init(validated modules: [any SchemaModule.Type]) {
        self.modules = modules
    }

    /// The modules of an account store: FabricStore's `core` module first, then `modules`.
    package static func accountStore(_ modules: [any SchemaModule.Type]) throws(SchemaModuleSetError) -> SchemaModuleSet {
        try SchemaModuleSet([CoreModule.self] + modules.filter { $0.id != CoreModule.id })
    }

    /// The registered module with `id`, if this build knows it.
    func module(_ id: SchemaModuleID) -> (any SchemaModule.Type)? {
        modules.first { $0.id == id }
    }

    /// The module types in registration order, the identity of the set.
    private var typeIdentities: [ObjectIdentifier] {
        modules.map { ObjectIdentifier($0) }
    }
}

extension SchemaModuleSet {
    /// Creates every module of the set on a fresh in-memory database exactly as a new file is created (`AccountStoreFile`
    /// and `SharedDatabase` do the same): the catalog's own table, then each module's `creation`, statement by statement in
    /// its written order, through `SchemaCatalog.apply`, in registration order. Returns the catalog's records.
    ///
    /// The connection carries the FTS5 bridge (`registerFabricText`), as every connection that opens the search file
    /// does, so the search file's `search_text` over the tokenizer `fabric` is created like any table.
    ///
    /// Test support for every module set the build declares: a module whose statements cannot run in their written order
    /// on a fresh file (an index listed before its table, a statement naming a table created later) fails here with the
    /// statement's failure, also while no test creates its file yet. The statement-plan probe cannot catch this: it runs
    /// every table before any index.
    package func createOnAFreshFile() throws(StoreFailure) -> [SchemaModuleRecord] {
        let connection: SQLiteConnection
        do {
            connection = try SQLiteConnection(path: ":memory:", mode: .createIfMissing)
        } catch {
            throw StoreFailure(error)
        }
        defer { connection.close() }
        do {
            try connection.registerFabricText()
        } catch {
            throw StoreFailure(error)
        }
        try StatementRunner.script(SchemaCatalog.creation, on: connection)
        for module in modules {
            _ = try SchemaCatalog.apply(.create(module), on: connection)
        }
        return try SchemaCatalog.records(on: connection)
    }

    /// The names of every table, index, trigger and view the set's modules create on a fresh file
    /// (`createOnAFreshFile`), the catalog's own and SQLite's left out: what an unqualified name could resolve to.
    package func schemaNamesOnAFreshFile() throws(StoreFailure) -> Set<String> {
        let connection: SQLiteConnection
        do {
            connection = try SQLiteConnection(path: ":memory:", mode: .createIfMissing)
        } catch {
            throw StoreFailure(error)
        }
        defer { connection.close() }
        do {
            try connection.registerFabricText()
        } catch {
            throw StoreFailure(error)
        }
        try StatementRunner.script(SchemaCatalog.creation, on: connection)
        let catalog = Set(try StatementRunner.rows(schemaNameQuery, NoBindings(), on: connection))
        for module in modules {
            _ = try SchemaCatalog.apply(.create(module), on: connection)
        }
        return Set(try StatementRunner.rows(schemaNameQuery, NoBindings(), on: connection)).subtracting(catalog)
    }

    /// The identifiers of the set's modules, in registration order.
    package var moduleIDs: [SchemaModuleID] {
        modules.map { $0.id }
    }
}

/// Two sets are equal when they register the same module types in the same order, so a new file of either has the same
/// schema: test support keys its per-process store templates by the set (`StoreTemplates`, CR-W13-28). Types, not IDs,
/// are compared, since tests declare different modules under one ID.
extension SchemaModuleSet: Hashable {
    /// Whether both register the same module types in the same order.
    package static func == (lhs: SchemaModuleSet, rhs: SchemaModuleSet) -> Bool {
        lhs.typeIdentities == rhs.typeIdentities
    }

    /// Hashes the module types in order.
    package func hash(into hasher: inout Hasher) {
        hasher.combine(typeIdentities)
    }
}

/// One row of a file's `schema_module` catalog.
package struct SchemaModuleRecord: Sendable, Equatable {
    /// The module.
    package let module: SchemaModuleID
    /// Its version in the file.
    package let version: SchemaVersion
    /// The lowest build allowed to read its tables.
    package let minReaderBuild: BuildFloor
    /// The lowest build allowed to write its tables.
    package let minWriterBuild: BuildFloor
}

/// What a build may do with a file, given its catalog (backbone 3.8).
package enum SchemaAccess: Sendable, Equatable {
    /// Read and write.
    case writable
    /// Read only: a module is newer than this build (fenced files) or excludes it as a writer; never written,
    /// never deleted.
    case readOnly(SchemaVersion)
    /// Not even readable: a module's `min_reader_build` is above this build.
    case unreadable(SchemaVersion)
}

/// The catalog of a file assessed against a build's modules.
struct SchemaVerdict {
    /// What the build may do.
    let access: SchemaAccess
    /// Modules the build must create or step forward, in order.
    let pending: [PendingSchemaWork]

    /// Assesses `records` for `build` under the file's evolution rule.
    init(records: [SchemaModuleRecord], modules: SchemaModuleSet, build: BuildNumber, evolution: SchemaEvolution) {
        if let blocked = records.first(where: { !$0.minReaderBuild.admits(build) }) {
            access = .unreadable(blocked.version)
        } else if let blocked = records.first(where: { !$0.minWriterBuild.admits(build) }) {
            access = .readOnly(blocked.version)
        } else if case .ownerMigrated = evolution,
            let newer = records.first(where: { record in
                modules.module(record.module).map { record.version > $0.currentVersion } ?? true
            })
        {
            access = .readOnly(newer.version)
        } else {
            access = .writable
        }
        pending = modules.modules.flatMap { module -> [PendingSchemaWork] in
            guard let record = records.first(where: { $0.module == module.id }) else {
                return [.create(module)]
            }
            return module.steps.filter { $0.from >= record.version }.map { .step(module, $0) }
        }
    }
}

/// One unit of schema work, applied in its own transaction.
enum PendingSchemaWork: Sendable {
    /// Create a module the file does not have yet.
    case create(any SchemaModule.Type)
    /// Run one step of a module.
    case step(any SchemaModule.Type, MigrationStep)

    /// The module concerned.
    var module: any SchemaModule.Type {
        switch self {
        case .create(let module), .step(let module, _): module
        }
    }
}

/// Whether a unit of schema work changed the file.
enum SchemaWorkOutcome: Sendable, Equatable {
    /// The work ran.
    case applied
    /// Another process (or an earlier attempt) already did it; nothing ran.
    case alreadyApplied
}

/// The `schema_module` catalog every Fabric database carries (backbone 3.2, 3.8).
enum SchemaCatalog {
    /// The catalog table.
    static let creation = """
        CREATE TABLE IF NOT EXISTS schema_module (
          module            TEXT    PRIMARY KEY,
          version           INTEGER NOT NULL,
          min_reader_build  INTEGER NOT NULL,
          min_writer_build  INTEGER NOT NULL
        ) STRICT, WITHOUT ROWID
        """

    /// Every catalog row.
    static func records(on connection: SQLiteConnection) throws(StoreFailure) -> [SchemaModuleRecord] {
        try StatementRunner.rows(CatalogQuery.all, NoBindings(), on: connection)
    }

    /// Applies one unit of work inside the caller's transaction, re-reading the catalog first so that a
    /// repeated or concurrent attempt changes nothing (DC 2.6: the version check is inside the transaction).
    static func apply(_ work: PendingSchemaWork, on connection: SQLiteConnection) throws(StoreFailure)
        -> SchemaWorkOutcome
    {
        let current = try records(on: connection).first { $0.module == work.module.id }
        switch (work, current) {
        case (.create(let module), .none):
            for sql in module.creation {
                try StatementRunner.script(sql.description, on: connection)
            }
            try StatementRunner.run(
                CatalogStatement.insert,
                Parameters(
                    module.id.rawValue, module.currentVersion.value, module.minReaderBuild.storedValue,
                    module.minWriterBuild.storedValue), on: connection)
            return .applied
        case (.create, .some):
            return .alreadyApplied
        case (.step(let module, let step), .some(let record)) where record.version == step.from:
            for sql in step.statements {
                try StatementRunner.script(sql.description, on: connection)
            }
            let reached: SchemaVersion
            do {
                reached = try step.from.next()
            } catch {
                throw .constraint(
                    ConstraintName(kind: .storeInvariant, detail: "schema module \(module.id) has no version after \(step.from)"))
            }
            let floors =
                reached == module.currentVersion
                ? ModuleFloors(reader: module.minReaderBuild, writer: module.minWriterBuild)
                : ModuleFloors(reader: record.minReaderBuild, writer: record.minWriterBuild)
            try StatementRunner.run(
                CatalogStatement.setVersion,
                Parameters(module.id.rawValue, reached.value, floors.reader.storedValue, floors.writer.storedValue),
                on: connection)
            return .applied
        case (.step, _):
            return .alreadyApplied
        }
    }
}

/// The two build floors a catalog row records after a step: the module's declared floors once the step
/// reaches the build's current version, the file's existing floors for an intermediate version.
private struct ModuleFloors {
    /// `min_reader_build`.
    let reader: BuildFloor
    /// `min_writer_build`.
    let writer: BuildFloor
}

/// Reads the catalog.
private enum CatalogQuery: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One catalog row.
    typealias Row = SchemaModuleRecord

    /// The SQL.
    var sql: StaticString {
        "SELECT module, version, min_reader_build, min_writer_build FROM schema_module ORDER BY module"
    }

    /// The catalog belongs to no module of its own; failures name it `catalog`.
    var module: SchemaModuleID { .catalog }
}

/// Writes the catalog.
private enum CatalogStatement: StoreStatement {
    /// Records a newly created module.
    case insert
    /// Records a module's new version and floors.
    case setVersion

    /// Module, version, reader floor and writer floor.
    typealias Bindings = Parameters<String, Int64, Int64, Int64>

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .insert:
            "INSERT INTO schema_module (module, version, min_reader_build, min_writer_build) VALUES (?, ?, ?, ?)"
        case .setVersion:
            "UPDATE schema_module SET version = ?2, min_reader_build = ?3, min_writer_build = ?4 WHERE module = ?1"
        }
    }

    /// The catalog.
    var module: SchemaModuleID { .catalog }
}

extension SchemaModuleRecord: SQLRowDecodable {
    /// Decodes a catalog row; a non-positive version or a negative floor is `corruptRow`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        module = SchemaModuleID(try row.text(0))
        let rawVersion = try row.int64(1)
        let rawReaderFloor = try row.int64(2)
        let rawWriterFloor = try row.int64(3)
        do {
            version = try SchemaVersion(rawVersion)
            minReaderBuild = try BuildFloor(storedValue: rawReaderFloor)
            minWriterBuild = try BuildFloor(storedValue: rawWriterFloor)
        } catch {
            throw row.failure(1, .outOfRange)
        }
    }
}

extension SchemaModuleID {
    /// The `schema_module` catalog itself, in failure locations.
    static let catalog = SchemaModuleID("catalog")
}

/// Why a module list cannot be registered.
package enum SchemaModuleSetError: Error, Sendable, Equatable {
    /// Two modules share an identifier.
    case duplicateModule(SchemaModuleID)
    /// The module's steps do not lead from version 1 to its current version.
    case stepsDoNotReachCurrentVersion(SchemaModuleID)
    /// The step at `position` does not start from version `position + 1`.
    case stepOutOfOrder(SchemaModuleID, position: Int)
    /// The module needs `requires`, which is not registered before it.
    case requiredModuleMissing(SchemaModuleID, requires: SchemaModuleID)
}

/// The names a file's schema declares, SQLite's own left out.
/// Every name.
private let schemaNameQuery: some StoreQuery<NoBindings, String> = CoreModule.query(
    "SELECT name FROM sqlite_schema WHERE name NOT LIKE 'sqlite\\_%' ESCAPE '\\'"
)
