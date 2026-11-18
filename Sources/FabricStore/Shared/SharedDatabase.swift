package import FabricCore
internal import FabricSQLite
package import Foundation
internal import os

/// A database that is not fenced: the inbox, the registry, `agent.sqlite` and `ui.sqlite` (backbone 3.1, 3.8).
///
/// Any process may open one. Opening checks the catalog against this build under the additive rule: a newer
/// build only adds, so an older build keeps reading and writing unless a module's floor excludes it, in
/// which case the database is opened on a connection that cannot write at all and every `write` throws
/// `schemaTooNew` (attack R1-IC-09). A damaged file follows its kind's `CorruptionPolicy`: `recreate` files
/// are renamed aside and recreated empty, `salvageReadOnly` files are reported and left byte-identical.
///
/// ```swift
/// switch try await SharedDatabase.open(paths.agentStore, kind: .agentStatus, modules: agentModules, profile: .agent) {
/// case .opened(let database): use(database)
/// case .recreated(let database, _): rebuildAgentStatus(database)   // PN 1.10.2
/// }
/// ```
package actor SharedDatabase {
    /// The file.
    package nonisolated let url: URL
    /// Its kind.
    package nonisolated let kind: StoreFileKind
    /// What this build may do with it.
    package nonisolated let access: SchemaAccess
    /// Whether opening renamed a damaged file aside.
    nonisolated let recovery: RecoveryPerformed
    /// The database's queue (see `StoreExecutors.swift`).
    nonisolated let queue: StoreQueue
    /// The connection: a writer when `access` is `writable`, otherwise one that cannot write the file.
    private let connection: SQLiteConnection
    /// The sealing key source, for databases with sealed columns.
    private let sealing: DatabaseSealing
    /// Checkpoints the log between the writer's transactions (DC 2.1); none for a database this build may not
    /// write.
    private let checkpointer: BackgroundCheckpointer?

    /// Opens (creating if missing) the database at `url` with this build's modules, on a dedicated thread; the folder
    /// that holds it is created only outside the account directories (`StoreFileKind.folder`). Its connections count in
    /// `census`: compositions leave it standalone (backbone 6.4), and a test that must show a simulated process closed
    /// every connection it opened passes one it reads (CR-W13-112). `checkpoints` decides when the background checkpointer
    /// runs: every composition keeps `standard` (DC 2.1); a test of the checkpointer's connection passes a threshold a
    /// small write reaches.
    package static func open(
        _ url: URL, kind: StoreFileKind, modules: SchemaModuleSet, profile: ConnectionProfile,
        sealing: DatabaseSealing = .notUsed, build: BuildNumber = BuildIdentity.buildNumber, census: ResourceCensus = .standalone(),
        checkpoints: CheckpointPolicy = .standard, checkpointObserver: (any CheckpointObserver)? = nil
    ) async throws(StoreFailure) -> SharedDatabaseOpening {
        let settings = PreparationSettings(
            profile: profile, build: build, census: census, checkpoints: checkpoints, observer: checkpointObserver)
        let result = await DedicatedThread.run(.localWork) {
            Result { () throws(StoreFailure) in
                SharedDatabase(url, kind: kind, sealing: sealing, prepared: try prepare(url, kind: kind, modules: modules, settings: settings))
            }
        }
        let database = try result.get()
        switch database.recovery {
        case .none: return .opened(database)
        case .renamedAside(let aside): return .recreated(database, aside: aside)
        }
    }

    /// Wraps a database prepared on the opening thread.
    private init(_ url: URL, kind: StoreFileKind, sealing: DatabaseSealing, prepared: PreparedDatabase) {
        self.url = url
        self.kind = kind
        self.sealing = sealing
        access = prepared.access
        connection = prepared.connection
        checkpointer = prepared.checkpointer
        recovery = prepared.recovery
        queue = StoreQueue(label: "app.fabric.store.shared")
    }

    /// Runs `body` in one `BEGIN IMMEDIATE` transaction; a database this build may not write throws
    /// `schemaTooNew` before anything runs. The generic crash points `shared.<kind>.beforeCommit` and
    /// `shared.<kind>.afterCommit` (DC 20.3) surround the `COMMIT`.
    package func write<Value: Sendable>(
        _ body: @Sendable (inout DatabaseTransaction) throws(StoreFailure) -> Value
    ) throws(StoreFailure) -> Value {
        switch access {
        case .writable: break
        case .readOnly(let version), .unreadable(let version): throw .schemaTooNew(version)
        }
        try StatementRunner.script("BEGIN IMMEDIATE", on: connection)
        let value: Value
        do {
            var transaction = DatabaseTransaction(connection: connection, sealing: sealing)
            value = try body(&transaction)
            try CrashSite.reach(CommitBoundary.shared(kind, .beforeCommit, file: url))
            try StatementRunner.script("COMMIT", on: connection)
        } catch {
            try? StatementRunner.script("ROLLBACK", on: connection)
            throw error
        }
        try CrashSite.reach(CommitBoundary.shared(kind, .afterCommit, file: url))
        return value
    }

    /// Runs `body` in one read transaction.
    package func read<Value: Sendable>(
        _ body: @Sendable (borrowing DatabaseTransaction) throws(StoreFailure) -> Value
    ) throws(StoreFailure) -> Value {
        try StatementRunner.script("BEGIN", on: connection)
        do {
            let transaction = DatabaseTransaction(connection: connection, sealing: sealing)
            let value = try body(transaction)
            try StatementRunner.script("COMMIT", on: connection)
            return value
        } catch {
            try? StatementRunner.script("ROLLBACK", on: connection)
            throw error
        }
    }

    /// Waits until every background checkpoint pass queued so far has ended (tests that need a pass to have run, such
    /// as the search outbox's, which deletes rows only up to a checkpointed commit); nil for a database this build may
    /// not write.
    package func checkpointsSettled() async -> CheckpointHistory? {
        await checkpointer?.settled()
    }

    /// Copies the whole log into the database file and truncates the log to nothing (`wal_checkpoint(TRUNCATE)`),
    /// between the writer's transactions: after a clearing (the search file's sign-out) no earlier frame stays in the
    /// log file. A reader or the checkpointer holding the log makes it fail with `busy`.
    package func truncateLog() throws(StoreFailure) {
        switch access {
        case .writable: break
        case .readOnly(let version), .unreadable(let version): throw .schemaTooNew(version)
        }
        let rows = try StatementRunner.rows(TruncatingCheckpoint.run, NoBindings(), on: connection)
        guard let row = rows.first, row.busy == 0 else {
            throw .busy
        }
    }

    /// Runs one background checkpoint pass now and waits for it (`BackgroundCheckpointer.passNow()`); nil for a database
    /// this build may not write.
    package func checkpointNow() async -> CheckpointHistory? {
        await checkpointer?.passNow()
    }

    /// The durability pragmas of the connection (store probe, weaker oracle).
    package func durabilityReport() throws(StoreFailure) -> DurabilityReport {
        try DurabilityReport.read(connection)
    }

    /// Closes every connection of the database for good, as the end of the process that opened it does (CR-W13-112).
    ///
    /// A process keeps its shared databases until it exits, so no composition root calls this; a crash world's end
    /// action does, because its simulated processes all live in the test process, whose descriptors only a close gives
    /// back (docs/TESTING.md "Crash injection"). A background pass the last commit queued runs first, then the
    /// checkpointer stops (a pass queued later runs nothing) and the writer's connection closes; the call returns once
    /// the checkpointer's own connection is closed too, so every connection the open made counts as closed in its
    /// census. Every later `read` or `write` fails as one on a closed connection (`SQLITE_MISUSE`). Closing again does
    /// nothing more.
    package func close() async {
        if let checkpointer {
            _ = await checkpointer.settled()
            checkpointer.stop()
        }
        connection.close()
        if let checkpointer {
            _ = await checkpointer.settled()
        }
    }

    /// Integrity, creation, catalog check and pending additive steps, on connections counted in the settings' census.
    private static func prepare(
        _ url: URL, kind: StoreFileKind, modules: SchemaModuleSet, settings: PreparationSettings
    ) throws(StoreFailure) -> PreparedDatabase {
        let profile = settings.profile
        let build = settings.build
        let opener = ConnectionOpener(kind: kind, profile: profile, census: settings.census)
        let recovery = try recoverIfDamaged(url, kind: kind, profile: profile)
        let exists = FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
        let records: [SchemaModuleRecord]
        if exists {
            let inspection = try opener.open(url, as: .inspection)
            defer { inspection.close() }
            records = try catalogRecords(on: inspection)
        } else {
            records = []
        }
        let verdict = SchemaVerdict(records: records, modules: modules, build: build, evolution: kind.evolution)
        switch verdict.access {
        case .unreadable(let version):
            throw .schemaTooNew(version)
        case .readOnly:
            let connection = try opener.open(url, as: .inspection)
            return PreparedDatabase(access: verdict.access, connection: connection, checkpointer: nil, recovery: recovery)
        case .writable:
            try prepareFolder(of: url, kind: kind)
            let connection = try opener.open(url, as: .writer(.sharedFile, creation: .createIfMissing))
            if !exists {
                try StatementRunner.script("PRAGMA auto_vacuum = INCREMENTAL; VACUUM", on: connection)
            }
            let checkpointer = try BackgroundCheckpointer.attached(
                to: connection, file: url, kind: kind, grant: .sharedFile, profile: profile, policy: settings.checkpoints,
                census: opener.census, observer: settings.observer)
            try applyPending(verdict.pending, on: connection, kind: kind, file: url)
            return PreparedDatabase(access: .writable, connection: connection, checkpointer: checkpointer, recovery: recovery)
        }
    }

    /// Creates the folder that holds `url`, or requires it when it is an account directory (`StoreFolder`).
    ///
    /// An account directory that is missing was never created or was retired by the logout journal's wipe (EI 1.11),
    /// so the open fails as an open of a file that cannot be opened (`io(code: 14)`) and creates nothing. A directory
    /// that leaves after this check makes SQLite's own open fail the same way: SQLite never creates a folder.
    private static func prepareFolder(of url: URL, kind: StoreFileKind) throws(StoreFailure) {
        let folder = url.deletingLastPathComponent()
        switch kind.folder {
        case .accountDirectory:
            switch FilePresence.of(folder) {
            case .present:
                return
            case .absent:
                throw StoreFailure(FileSystemFailure(.openFile, errno: ENOENT))
            case .unknown(let failure):
                throw failure
            }
        case .createdOnOpen:
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            } catch {
                throw StoreFailure(FileSystemFailure(.createDirectory, error: error))
            }
        }
    }

    /// Renames a damaged `recreate` file aside; reports a damaged `salvageReadOnly` file without touching it.
    private static func recoverIfDamaged(_ url: URL, kind: StoreFileKind, profile: ConnectionProfile) throws(StoreFailure)
        -> RecoveryPerformed
    {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            return .none
        }
        switch (CorruptionRecovery.inspect(url, kind: kind, profile: profile), kind.corruptionPolicy) {
        case (.sound, _):
            return .none
        case (.damaged, .recreate):
            return .renamedAside(try CorruptionRecovery.renameAside(url))
        case (.damaged, .salvageReadOnly):
            Log.store.fault("\(url.lastPathComponent, privacy: .public) is damaged; left untouched for read-only salvage")
            throw .corrupt
        case (.unreadable(let failure), _):
            throw failure
        }
    }

    /// The catalog of an existing file; a file without one (created by a crashed first open) has no modules.
    private static func catalogRecords(on connection: SQLiteConnection) throws(StoreFailure) -> [SchemaModuleRecord] {
        let tables = try StatementRunner.rows(CatalogPresenceQuery.count, NoBindings(), on: connection)
        guard tables.first == 1 else {
            return []
        }
        return try SchemaCatalog.records(on: connection)
    }

    /// Creates the catalog and missing modules and runs additive steps, each in its own transaction.
    private static func applyPending(
        _ pending: [PendingSchemaWork], on connection: SQLiteConnection, kind: StoreFileKind, file: URL
    ) throws(StoreFailure) {
        try inTransaction(connection, kind: kind, file: file) { () throws(StoreFailure) in
            try StatementRunner.script(SchemaCatalog.creation, on: connection)
        }
        for work in pending {
            try inTransaction(connection, kind: kind, file: file) { () throws(StoreFailure) in
                _ = try SchemaCatalog.apply(work, on: connection)
            }
        }
    }

    /// Runs `body` in `BEGIN IMMEDIATE ... COMMIT`, rolling back on failure, with the same generic crash points
    /// around the `COMMIT` as `write`.
    private static func inTransaction(
        _ connection: SQLiteConnection, kind: StoreFileKind, file: URL, _ body: () throws(StoreFailure) -> Void
    ) throws(StoreFailure) {
        try StatementRunner.script("BEGIN IMMEDIATE", on: connection)
        do {
            try body()
            try CrashSite.reach(CommitBoundary.shared(kind, .beforeCommit, file: file))
            try StatementRunner.script("COMMIT", on: connection)
        } catch {
            try? StatementRunner.script("ROLLBACK", on: connection)
            throw error
        }
        try CrashSite.reach(CommitBoundary.shared(kind, .afterCommit, file: file))
    }
}

/// The result of opening a shared database.
package enum SharedDatabaseOpening: Sendable {
    /// The file opened as it was (or was created new).
    case opened(SharedDatabase)
    /// The file was damaged, renamed aside to `aside` and recreated empty; its owner runs its rebuild.
    case recreated(SharedDatabase, aside: URL)

    /// The database either way.
    package var database: SharedDatabase {
        switch self {
        case .opened(let database), .recreated(let database, _): database
        }
    }
}

/// Whether a shared database has sealed columns.
package enum DatabaseSealing: Sendable {
    /// No sealed columns; sealing in a transaction is a Fabric bug.
    case notUsed
    /// Sealed columns under this provider's key.
    case provider(any SealingKeyProvider)
    /// Sealed columns whose rows are sealed with different keys (`ui.sqlite`'s drafts, each with its own account's): every
    /// seal and unseal names its key (`DatabaseTransaction.seal(_:column:rowKey:with:)`), and one that does not is a
    /// Fabric bug.
    case perRowKeys
}

/// Whether opening renamed a damaged file aside.
enum RecoveryPerformed: Sendable {
    /// Nothing was renamed.
    case none
    /// The damaged file now lives at this URL.
    case renamedAside(URL)
}

/// How the blocking open makes its connections.
private struct PreparationSettings: Sendable {
    /// The process's connection sizes.
    let profile: ConnectionProfile
    /// The build the catalog is judged against.
    let build: BuildNumber
    /// Where the connections count.
    let census: ResourceCensus
    /// When the writer's log is checkpointed in the background.
    let checkpoints: CheckpointPolicy
    /// Who learns which commits a background pass made durable.
    let observer: (any CheckpointObserver)?
}

/// The outcome of the blocking open.
private struct PreparedDatabase {
    /// What the build may do.
    let access: SchemaAccess
    /// The connection to use.
    let connection: SQLiteConnection
    /// The writer's checkpointer, when the database is writable.
    let checkpointer: BackgroundCheckpointer?
    /// Whether a damaged file was renamed aside.
    let recovery: RecoveryPerformed
}

/// Whether a file has a catalog yet.
enum CatalogPresenceQuery: StoreQuery {
    /// The number of catalog tables (0 or 1).
    case count

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM sqlite_schema WHERE type = 'table' AND name = 'schema_module'" }
    /// The catalog.
    var module: SchemaModuleID { .catalog }
}

/// `PRAGMA wal_checkpoint(TRUNCATE)` and its answer.
private enum TruncatingCheckpoint: StoreQuery {
    /// The checkpoint.
    case run

    /// No parameters.
    typealias Bindings = NoBindings
    /// `busy, log, checkpointed`.
    typealias Row = TruncatingCheckpointRow

    /// The SQL.
    var sql: StaticString { "PRAGMA wal_checkpoint(TRUNCATE)" }
    /// The catalog's module: the pragma names no table.
    var module: SchemaModuleID { .core }
}

/// The row `PRAGMA wal_checkpoint(TRUNCATE)` returns.
private struct TruncatingCheckpointRow: SQLRowDecodable, Sendable {
    /// 1 when the checkpoint could not finish.
    let busy: Int64

    /// Decodes `busy`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        busy = try row.int64(0)
    }
}
