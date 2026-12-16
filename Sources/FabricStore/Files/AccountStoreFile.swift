package import FabricCore
internal import FabricSQLite
package import Foundation
internal import os

/// Creation of a new account store (backbone 2.6, 3.8; DC 22, row 22.5).
///
/// The store is built under `store.sqlite.creating`, brought to every module's current version in one
/// transaction, moved to `awaitingFirstSync`, checkpointed and closed, and only then renamed into place, so
/// no process ever opens a half-created store. Creation is app-only (login) and happens before any owner
/// exists; the creator then acquires the store like any owner.
package enum AccountStoreFile {
    /// Creates the store of `store` with a new random identity and returns it; the `ownership` row names `process` as
    /// the creating run (the composition's, `RuntimeEnvironment.process`, when a runtime creates it), and its creating
    /// connection counts in `census` (backbone 6.4), the composition's when a runtime creates it.
    package static func create(
        _ store: StoreLocation, modules: SchemaModuleSet, creator: ProcessRole,
        build: BuildNumber = BuildIdentity.buildNumber, process: ProcessIdentity = .current, census: ResourceCensus = .standalone()
    ) throws(StoreFailure) -> StoreID {
        let storeID = StoreID.random()
        try create(store, identity: storeID, modules: modules, creator: creator, build: build, process: process, census: census)
        return storeID
    }

    /// Creates the store of `store` with the identity `storeID` chosen before it exists: login creates the sealing
    /// item that names the store first (EI 1.6, 1.9; C29: key before database), so the store must carry that ID
    /// (CR-W12-2). `auto_vacuum = INCREMENTAL` takes effect through a `VACUUM` of the still empty file: the writer
    /// connection has already switched it to WAL, which wrote its header with auto-vacuum off, and the compaction job's
    /// `incremental_vacuum` chunks return nothing to the file system without it (DC 2.1, 16; CR-W12-11). The
    /// `ownership` row names `process` as the creating run, and the creating connection counts in `census` (backbone
    /// 6.4).
    package static func create(
        _ store: StoreLocation, identity storeID: StoreID, modules: SchemaModuleSet, creator: ProcessRole,
        build: BuildNumber = BuildIdentity.buildNumber, process: ProcessIdentity = .current, census: ResourceCensus = .standalone()
    ) throws(StoreFailure) {
        let paths = store.paths
        try prepareCreation(paths)
        let connection = try ConnectionOpener(kind: .accountStore, profile: ConnectionProfile(creator), census: census)
            .open(paths.creatingStore, as: .writer(.creation(paths), creation: .createIfMissing))
        defer { connection.close() }
        try StatementRunner.script("PRAGMA auto_vacuum = INCREMENTAL; VACUUM", on: connection)
        try inTransaction(connection) { () throws(StoreFailure) in
            try StatementRunner.script(SchemaCatalog.creation, on: connection)
            for module in modules.modules {
                _ = try SchemaCatalog.apply(.create(module), on: connection)
            }
            try StatementRunner.run(
                CoreCreationStatement.meta, Parameters(storeID.bytes, StoreLifecycle.creating), on: connection)
            try StatementRunner.run(
                CoreCreationOwnershipStatement.ownership,
                Parameters(creator.rawValue, Int64(process.pid), build), on: connection)
        }
        try inTransaction(connection) { () throws(StoreFailure) in
            try StatementRunner.run(StoreMetaSQL.setLifecycle, StoreLifecycle.awaitingFirstSync, on: connection)
        }
        try install(connection, paths)
        Log.store.notice("account store created")
    }

    /// Makes the store of `store` a copy of `template`, a closed store that `create` made and nobody has owned, with
    /// the identity `storeID` and `creator` as its creator: the result is the store `create` would have made with
    /// the same modules and identity (CR-W13-28).
    ///
    /// The copy is a clone on APFS (`FileManager` copies with `COPYFILE_CLONE`), made under `store.sqlite.creating`
    /// and renamed into place like a created store, so only its identity and ownership rows are written: the creation
    /// statements' own values, as `UPDATE`s, the `ownership` row naming `process` as `create`'s does. Test support
    /// (`StoreTemplates` in FabricTestStore) uses it so that each test gets a store without running every module's
    /// DDL; FabricStoreTests' creation tests keep `create`.
    package static func adopt(
        template: URL, as store: StoreLocation, identity storeID: StoreID, creator: ProcessRole, build: BuildNumber,
        process: ProcessIdentity = .current
    ) throws(StoreFailure) {
        let paths = store.paths
        try prepareCreation(paths)
        do {
            try FileManager.default.copyItem(at: template, to: paths.creatingStore)
        } catch {
            throw StoreFailure(FileSystemFailure(.copy, error: error))
        }
        let connection = try ConnectionOpener(kind: .accountStore, profile: ConnectionProfile(creator))
            .open(paths.creatingStore, as: .writer(.creation(paths)))
        defer { connection.close() }
        try inTransaction(connection) { () throws(StoreFailure) in
            try requireNewlyCreated(connection)
            try StatementRunner.run(
                CoreCreationStatement.adoptedMeta, Parameters(storeID.bytes, StoreLifecycle.awaitingFirstSync),
                on: connection)
            try StatementRunner.run(
                CoreCreationOwnershipStatement.adoptedOwnership,
                Parameters(creator.rawValue, Int64(process.pid), build), on: connection)
        }
        try install(connection, paths)
        Log.store.notice("account store adopted from a template")
    }

    /// Refuses an existing store, then prepares the account directory and clears a `.creating` file an interrupted
    /// creation left.
    private static func prepareCreation(_ paths: AccountPaths) throws(StoreFailure) {
        guard !FileManager.default.fileExists(atPath: paths.store.path(percentEncoded: false)) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "an account store already exists"))
        }
        try prepareDirectories(paths)
        StoreFiles.removeLeftovers(of: paths.creatingStore)
    }

    /// Checkpoints the `.creating` file into its main file, closes it and renames it into place.
    private static func install(_ connection: SQLiteConnection, _ paths: AccountPaths) throws(StoreFailure) {
        _ = try StatementRunner.scalar("PRAGMA wal_checkpoint(TRUNCATE)", on: connection)
        connection.close()
        do {
            try FileManager.default.moveItem(at: paths.creatingStore, to: paths.store)
        } catch {
            throw StoreFailure(FileSystemFailure(.rename, error: error))
        }
        StoreFiles.removeLeftovers(of: paths.creatingStore)
    }

    /// A template must be a store as `create` leaves it: awaiting its first sync, no commit and no acquisition yet.
    /// Adopting anything else would keep its rows under a new identity.
    private static func requireNewlyCreated(_ connection: SQLiteConnection) throws(StoreFailure) {
        let meta = try CoreQueries.single(StatementRunner.rows(StoreMetaSQL.metadata, NoBindings(), on: connection))
        let generation = try CoreQueries.single(
            StatementRunner.rows(CoreWriterQuery.generation, NoBindings(), on: connection))
        guard meta.lifecycle == .awaitingFirstSync, meta.commitSeq.value == 0, generation == 0 else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the template is not a newly created store"))
        }
    }

    /// The account directory with `staging/spill/`, and `accounts/` excluded from backup (backbone 3.1).
    private static func prepareDirectories(_ paths: AccountPaths) throws(StoreFailure) {
        do {
            try FileManager.default.createDirectory(at: paths.spill, withIntermediateDirectories: true)
        } catch {
            throw StoreFailure(FileSystemFailure(.createDirectory, error: error))
        }
        do {
            var accounts = paths.directory.deletingLastPathComponent()
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try accounts.setResourceValues(values)
        } catch {
            throw StoreFailure(FileSystemFailure(.excludeFromBackup, error: error))
        }
    }

    /// Runs `body` in `BEGIN IMMEDIATE ... COMMIT`, rolling back on failure.
    private static func inTransaction(
        _ connection: SQLiteConnection, _ body: () throws(StoreFailure) -> Void
    ) throws(StoreFailure) {
        try StatementRunner.script("BEGIN IMMEDIATE", on: connection)
        do {
            try body()
            try StatementRunner.script("COMMIT", on: connection)
        } catch {
            try? StatementRunner.script("ROLLBACK", on: connection)
            throw error
        }
    }
}

/// File operations shared by store creation and corruption recovery.
enum StoreFiles {
    /// The `-wal` and `-shm` companions of a database file.
    static func companions(of url: URL) -> [URL] {
        ["-wal", "-shm"].map { URL(filePath: url.path(percentEncoded: false) + $0) }
    }

    /// Deletes a database file and its companions; only for Fabric's own temporary files (`.creating`), which
    /// backbone 5.4 does not count as destruction.
    static func removeLeftovers(of url: URL) {
        ([url] + companions(of: url)).forEach { try? FileManager.default.removeItem(at: $0) }
    }
}
