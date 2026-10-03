package import FabricCore
internal import FabricSQLite
internal import Foundation
internal import os

/// Creation of a new account store (backbone 2.6, 3.8; DC 22, row 22.5).
///
/// The store is built under `store.sqlite.creating`, brought to every module's current version in one
/// transaction, moved to `awaitingFirstSync`, checkpointed and closed, and only then renamed into place, so
/// no process ever opens a half-created store. Creation is app-only (login) and happens before any owner
/// exists; the creator then acquires the store like any owner.
package enum AccountStoreFile {
    /// Creates the store of `store` and returns its new identity.
    package static func create(
        _ store: StoreLocation, modules: SchemaModuleSet, creator: ProcessRole,
        build: BuildNumber = BuildIdentity.buildNumber
    ) throws(StoreFailure) -> StoreID {
        let manager = FileManager.default
        let paths = store.paths
        guard !manager.fileExists(atPath: paths.store.path(percentEncoded: false)) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "an account store already exists"))
        }
        try prepareDirectories(paths)
        StoreFiles.removeLeftovers(of: paths.creatingStore)
        let storeID = StoreID.random()
        let connection = try ConnectionOpener(kind: .accountStore, profile: ConnectionProfile(creator))
            .open(paths.creatingStore, as: .writer, mode: .createIfMissing)
        defer { connection.close() }
        try StatementRunner.script("PRAGMA auto_vacuum = INCREMENTAL", on: connection)
        try inTransaction(connection) { () throws(StoreFailure) in
            try StatementRunner.script(SchemaCatalog.creation, on: connection)
            for module in modules.modules {
                _ = try SchemaCatalog.apply(.create(module), on: connection)
            }
            try StatementRunner.run(
                CoreCreationStatement.meta, Parameters(storeID.bytes, StoreLifecycle.creating), on: connection)
            try StatementRunner.run(
                CoreCreationOwnershipStatement.ownership,
                Parameters(creator.rawValue, Int64(ProcessInfo.processInfo.processIdentifier), build), on: connection)
        }
        try inTransaction(connection) { () throws(StoreFailure) in
            try StatementRunner.run(CoreLifecycleStatement.set, StoreLifecycle.awaitingFirstSync, on: connection)
        }
        _ = try StatementRunner.scalar("PRAGMA wal_checkpoint(TRUNCATE)", on: connection)
        connection.close()
        do {
            try manager.moveItem(at: paths.creatingStore, to: paths.store)
        } catch {
            throw StoreFailure(FileSystemFailure(.rename, error: error))
        }
        StoreFiles.removeLeftovers(of: paths.creatingStore)
        Log.store.notice("account store created")
        return storeID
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
