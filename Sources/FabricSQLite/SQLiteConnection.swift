internal import Foundation
internal import SQLite3

/// One SQLite database connection: the only owner of a `sqlite3*` handle in Fabric (backbone 1.1, 1.6).
///
/// Not `Sendable`: a connection belongs to exactly one actor of FabricStore, which runs every call on its own
/// serial queue (backbone 6.1), so the handle is never used from two threads at once and the connection is
/// opened in SQLite's multi-thread mode (`SQLITE_OPEN_NOMUTEX`). Statements are prepared once per connection
/// and cached by their SQL text (DC 2.2). Every failure is returned as a classified `SQLiteFailure`.
///
/// The connection counts its own work (`work`, a `WorkReading`): statements executed and prepared, SQLite's
/// statement counters, commits its WAL hook saw and the pages it asked its pager for. Every statement counts,
/// whether it came from `prepared`, `prepareUncached` or a script `execute` runs. Tests compare two readings
/// to check performance by counted work instead of by a clock (docs/TESTING.md rule 4); nothing decides on them.
///
/// ```swift
/// let connection = try SQLiteConnection(path: url.path, mode: .createIfMissing)
/// try connection.execute("PRAGMA journal_mode = WAL")
/// ```
///
/// Safety: the `sqlite3*` handle belongs to this connection alone, which is not `Sendable` and runs on its store
/// actor's serial queue, so no two threads use it; `lifecycle` closes it once, after `close()` has finalized every
/// statement prepared on it, and every call after that fails as `misuse` instead of touching the freed handle.
@safe package final class SQLiteConnection {
    /// The handle while open; every call after `close()` fails with `misuse` instead of touching freed memory.
    private var lifecycle: ConnectionLifecycle
    /// Statements prepared on this connection, by SQL text.
    private var cache: [String: SQLiteStatement] = [:]
    /// The connection's work counters, shared with its statements and its WAL hook, which add to them.
    private let ledger = SQLiteWorkLedger()
    /// The observer `sqlite3_wal_hook` calls, kept alive for as long as SQLite may call it.
    private var walObserver: WALCommitObserver?
    /// Where this connection and its statements are counted (backbone 6.4).
    private let counting: SQLiteCounting

    /// Opens the database file at `path` on the process's default VFS, counted in `counting`.
    package convenience init(path: String, mode: SQLiteOpenMode, counting: SQLiteCounting = .uncounted) throws(SQLiteFailure) {
        try self.init(path: path, mode: mode, fileSystem: .processDefault, counting: counting)
    }

    /// Opens the database file at `path` on `fileSystem`.
    ///
    /// In a debug build of a process that runs tests, the test VFS is installed as the default before the first
    /// connection opens (`SQLiteTestVFS.installInTestProcess`), so every store a test creates skips real flushes
    /// and reports its syncs to the sync ledger. The connection counts itself in `counting` once it is open, until
    /// `close()` or its deinit, and every statement from its prepare until its finalisation.
    package init(
        path: String, mode: SQLiteOpenMode, fileSystem: SQLiteFileSystem, counting: SQLiteCounting = .uncounted
    ) throws(SQLiteFailure) {
        self.counting = counting
        #if DEBUG
            SQLiteTestVFS.installInTestProcess()
        #endif
        var opened: OpaquePointer?
        let status: Int32
        switch fileSystem {
        case .processDefault:
            status = unsafe sqlite3_open_v2(path, &opened, mode.flags, nil)
        case .unix:
            status = unsafe sqlite3_open_v2(path, &opened, mode.flags, "unix")
        case .sealedPages:
            do {
                try SealedPageVFS.install()
            } catch {
                throw SQLiteFailure(extendedCode: SQLITE_CANTOPEN, systemError: .none, message: "the sealed-page layer did not install")
            }
            // No link anywhere in the path (DC 2.8.6, finding 1); an attached file inherits the flag.
            status = unsafe sqlite3_open_v2(path, &opened, mode.flags | SQLITE_OPEN_NOFOLLOW, SealedPageVFS.name)
        }
        guard let handle = unsafe opened else {
            throw SQLiteFailure(extendedCode: status, systemError: .none, message: "sqlite3_open_v2 returned no handle")
        }
        guard status == SQLITE_OK else {
            let failure = unsafe SQLiteConnection.failure(of: handle, status: status)
            unsafe sqlite3_close_v2(handle)
            throw failure
        }
        unsafe sqlite3_extended_result_codes(handle, 1)
        let functions = unsafe NaturalNameKey.register(on: handle)
        guard functions == SQLITE_OK else {
            let failure = unsafe SQLiteConnection.failure(of: handle, status: functions)
            unsafe sqlite3_close_v2(handle)
            throw failure
        }
        unsafe lifecycle = .open(handle)
        counting.connectionOpened()
        #if DEBUG
            OpenConnectionLedger.opened(ObjectIdentifier(self), path: path)
        #endif
    }

    /// The work this connection has done since it opened; subtract two readings for the work in between.
    ///
    /// After `close()` the reading stays at its last value, so a test can read it once the connection is gone.
    package var work: WorkReading {
        ledger.reading(pageRequests: pageRequests)
    }

    /// The SQLite virtual-machine steps of every statement run on this connection since it opened
    /// (`WorkReading.virtualMachineSteps`); `WriteTransaction` and `ReadTransaction` count their work from it.
    package var virtualMachineSteps: Int64 { ledger.virtualMachineSteps }

    /// Runs of prepared statements since the connection opened (`WorkReading.executedStatements`).
    package var executedStatements: Int64 { ledger.executedStatements }

    /// Statements compiled since the connection opened; a cached statement adds none
    /// (`WorkReading.preparedStatements`).
    package var preparedStatements: Int64 { ledger.preparedStatements }

    /// Steps forward of full table scans since the connection opened (`WorkReading.fullScanSteps`).
    package var fullScanSteps: Int64 { ledger.fullScanSteps }

    /// Sorts the plans of this connection's statements needed (`WorkReading.sorts`).
    package var sorts: Int64 { ledger.sorts }

    /// Steps forward of the loops that filled automatic indexes for this connection's statements
    /// (`WorkReading.autoIndexSteps`).
    package var autoIndexSteps: Int64 { ledger.autoIndexSteps }

    /// Commits that appended frames to the write-ahead log, counted by the WAL hook once `observeWALCommits`
    /// installed it (`WorkReading.commits`). The hook is not installed for counting alone, because installing it
    /// turns off SQLite's automatic checkpoint, which only writers give up (DC 2.1).
    package var commitCount: Int64 { ledger.commits }

    /// Pages this connection asked its pager for, from cache or from disk, since it opened
    /// (`WorkReading.pageRequests`).
    ///
    /// `sqlite3_db_status64` fails only for an unknown counter or a null handle, neither of which can reach it
    /// here, so its status is not checked. A closed connection reports the count it had when it closed.
    package var pageRequests: Int64 {
        switch unsafe lifecycle {
        case .open(let handle):
            unsafe SQLiteConnection.pageRequests(of: handle)
        case .closed(let finalPageRequests):
            finalPageRequests
        }
    }

    /// Runs one or more SQL statements in order, discarding any rows they return (pragmas, DDL, transaction
    /// control, schema steps and scripts). The first failure stops the script and is thrown; the statements before
    /// it stay done.
    ///
    /// Each statement is compiled, stepped to its end and finalised as an ordinary `SQLiteStatement`, as
    /// `sqlite3_exec` would run it, so its work joins the ledger like any other statement's: one prepared and one
    /// executed statement each, and its virtual-machine, full-scan, sort and automatic-index counts. Work a
    /// schema step or a script does is therefore never missing from `work` or from a transaction's
    /// `statementSteps`. Text that holds only whitespace or comments compiles to no statement and counts nothing.
    package func execute(_ sql: String) throws(SQLiteFailure) {
        let handle = try unsafe openHandle()
        let text = Array(sql.utf8CString)
        let outcome = text.withUnsafeBufferPointer { buffer in
            unsafe runScript(buffer, on: handle)
        }
        if case .failure(let failure) = outcome {
            throw failure
        }
    }

    /// Compiles and runs each statement of the NUL-terminated SQL text in `script`, as `execute(_:)` describes;
    /// returns the first failure instead of throwing, because the buffer's closure cannot throw a typed error.
    private func runScript(_ script: UnsafeBufferPointer<CChar>, on handle: OpaquePointer)
        -> Result<Void, SQLiteFailure>
    {
        guard let start = script.baseAddress else {
            return .success(())
        }
        var cursor = unsafe start
        while unsafe cursor.pointee != 0 {
            var prepared: OpaquePointer?
            var tail: UnsafePointer<CChar>?
            let status = unsafe sqlite3_prepare_v3(handle, cursor, -1, 0, &prepared, &tail)
            guard status == SQLITE_OK else {
                return .failure(unsafe SQLiteConnection.failure(of: handle, status: status))
            }
            if let compiled = unsafe prepared {
                ledger.preparedStatements &+= 1
                let statement = unsafe SQLiteStatement(handle: compiled, connection: handle, ledger: ledger, counting: counting)
                defer { statement.finalize() }
                do {
                    while try statement.step() == .row {}
                } catch {
                    return .failure(error)
                }
            }
            guard let next = unsafe tail, unsafe next > cursor else {
                return .success(())
            }
            unsafe cursor = unsafe next
        }
        return .success(())
    }

    /// The rowid of the most recent successful insert on this connection (`sqlite3_last_insert_rowid`).
    ///
    /// Callers read it right after stepping their own single-row insert; the connection's one serial executor
    /// guarantees that no other insert ran in between (backbone 6.1).
    package func lastInsertedRowID() throws(SQLiteFailure) -> Int64 {
        let handle = try unsafe openHandle()
        return unsafe sqlite3_last_insert_rowid(handle)
    }

    /// The statement for `sql`, prepared on first use and reset with its bindings cleared on every later use.
    package func prepared(_ sql: String) throws(SQLiteFailure) -> SQLiteStatement {
        if let statement = cache[sql] {
            try statement.reset()
            return statement
        }
        let statement = try prepareUncached(sql)
        cache[sql] = statement
        counting.statementCached(sql)
        return statement
    }

    /// A statement prepared for one use only (probes and pragmas with computed text); finalised on release.
    package func prepareUncached(_ sql: String) throws(SQLiteFailure) -> SQLiteStatement {
        let handle = try unsafe openHandle()
        var prepared: OpaquePointer?
        let status = unsafe sqlite3_prepare_v3(handle, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &prepared, nil)
        guard status == SQLITE_OK else {
            throw unsafe SQLiteConnection.failure(of: handle, status: status)
        }
        guard let statement = unsafe prepared else {
            throw SQLiteFailure(
                extendedCode: SQLITE_MISUSE, systemError: .none, message: "the SQL text holds no statement")
        }
        ledger.preparedStatements &+= 1
        return unsafe SQLiteStatement(handle: statement, connection: handle, ledger: ledger, counting: counting)
    }

    /// Calls `observer` after every commit that wrote frames to the write-ahead log, on the committing thread,
    /// with the number of frames the log holds now (`sqlite3_wal_hook`).
    ///
    /// The hook replaces SQLite's automatic checkpoint (`wal_autocheckpoint` reads 0 afterwards), so the commit
    /// itself never checkpoints; the observer must return at once (it runs before `COMMIT` returns to the
    /// caller) and hands any checkpoint to another connection. Set it after the connection's pragmas, because
    /// `PRAGMA wal_autocheckpoint` replaces the hook. From then on every such commit also adds one to
    /// `commitCount`.
    package func observeWALCommits(_ observer: @escaping @Sendable (WALSchema, WALFrameCount) -> Void) throws(SQLiteFailure) {
        let handle = try unsafe openHandle()
        let box = WALCommitObserver(observer, ledger: ledger)
        walObserver = box
        _ = unsafe sqlite3_wal_hook(handle, walCommitCallback, unsafe Unmanaged.passUnretained(box).toOpaque())
    }

    /// Sets a per-connection option of `sqlite3_db_config` and returns the state SQLite reports afterwards.
    package func configure(_ option: SQLiteConnectionOption, _ state: SQLiteSwitch) throws(SQLiteFailure)
        -> SQLiteSwitch
    {
        try callDatabaseConfig(option.code, value: state.argument)
    }

    /// The current state of a per-connection option of `sqlite3_db_config`.
    package func state(of option: SQLiteConnectionOption) throws(SQLiteFailure) -> SQLiteSwitch {
        try callDatabaseConfig(option.code, value: -1)
    }

    /// How long a statement waits for a lock held by another connection before failing with `busy`.
    package func setBusyTimeout(milliseconds: Int32) throws(SQLiteFailure) {
        let handle = try unsafe openHandle()
        let status = unsafe sqlite3_busy_timeout(handle, milliseconds)
        guard status == SQLITE_OK else {
            throw unsafe SQLiteConnection.failure(of: handle, status: status)
        }
    }

    /// Sets a run-time limit of this connection (`sqlite3_limit`), for example the largest string or blob a
    /// statement may bind or produce. SQLite silently lowers a value above its compile-time bound to that
    /// bound, so `limit(of:)` reports what actually applies; values above `Int32.max` clamp to it.
    package func setLimit(_ limit: SQLiteLimit, to value: UInt32) throws(SQLiteFailure) {
        let handle = try unsafe openHandle()
        unsafe sqlite3_limit(handle, limit.code, Int32(clamping: value))
    }

    /// The value a run-time limit of this connection currently has.
    package func limit(of limit: SQLiteLimit) throws(SQLiteFailure) -> Int32 {
        let handle = try unsafe openHandle()
        return unsafe sqlite3_limit(handle, limit.code, -1)
    }

    /// The name of the VFS the connection's main database runs on (`SQLITE_FCNTL_VFS_POINTER`): `fabric-test` for
    /// the test VFS, `unix` for the plain one.
    package func fileSystemName() throws(SQLiteFailure) -> String {
        let handle = try unsafe openHandle()
        var vfs: UnsafeMutablePointer<sqlite3_vfs>?
        let status = unsafe sqlite3_file_control(handle, "main", SQLITE_FCNTL_VFS_POINTER, &vfs)
        guard status == SQLITE_OK, let vfs = unsafe vfs, let name = unsafe vfs.pointee.zName else {
            throw unsafe SQLiteConnection.failure(of: handle, status: status == SQLITE_OK ? SQLITE_NOTFOUND : status)
        }
        return unsafe String(cString: name)
    }

    /// The reserved bytes per page of `schema` (`SQLITE_FCNTL_RESERVE_BYTES`, DC 2.8.1): sets them to `bytes` first when
    /// given, which takes effect only on a database whose first page is not written yet; returns the value in force.
    package func reservedBytes(of schema: String, setting bytes: Int32? = nil) throws(SQLiteFailure) -> Int32 {
        let handle = try unsafe openHandle()
        var value: Int32 = bytes ?? -1
        let status = unsafe sqlite3_file_control(handle, schema, SQLITE_FCNTL_RESERVE_BYTES, &value)
        guard status == SQLITE_OK else {
            throw unsafe SQLiteConnection.failure(of: handle, status: status)
        }
        guard bytes != nil else {
            return value
        }
        var current: Int32 = -1
        _ = unsafe sqlite3_file_control(handle, schema, SQLITE_FCNTL_RESERVE_BYTES, &current)
        return current
    }

    /// Copies the database `schema` of this connection into `destination`'s main database with SQLite's backup API,
    /// page by page, in one pass (DC 2.8.9, the key change). Both connections stay open; `destination` must not be
    /// in a transaction.
    package func backup(_ schema: String, into destination: SQLiteConnection) throws(SQLiteFailure) {
        let source = try unsafe openHandle()
        let target = try unsafe destination.openHandle()
        guard let backup = unsafe sqlite3_backup_init(target, "main", source, schema) else {
            throw unsafe SQLiteConnection.failure(of: target, status: sqlite3_errcode(target))
        }
        let stepped = unsafe sqlite3_backup_step(backup, -1)
        let finished = unsafe sqlite3_backup_finish(backup)
        guard stepped == SQLITE_DONE, finished == SQLITE_OK else {
            throw unsafe SQLiteConnection.failure(of: target, status: stepped == SQLITE_DONE ? finished : stepped)
        }
    }

    /// How SQLite opened the connection's main database (`sqlite3_db_readonly`): `readOnly` for a connection opened with
    /// `SQLITE_OPEN_READONLY`, whose file descriptor cannot write the file, so neither a statement nor a checkpoint nor
    /// the close of the connection changes it. `PRAGMA query_only` does not make a connection read-only in this sense.
    package func fileAccess() throws(SQLiteFailure) -> SQLiteFileAccess {
        let handle = try unsafe openHandle()
        return unsafe sqlite3_db_readonly(handle, "main") == 1 ? .readOnly : .readWrite
    }

    /// Rows changed by the most recent `INSERT`, `UPDATE` or `DELETE` on this connection; compare-and-set
    /// writers read it, so a closed connection throws `misuse` rather than reporting that no row changed.
    package func changes() throws(SQLiteFailure) -> Int64 {
        let handle = try unsafe openHandle()
        return unsafe sqlite3_changes64(handle)
    }

    /// Whether a transaction is open on this connection; a closed connection has none.
    package var transactionState: SQLiteTransactionState {
        switch unsafe lifecycle {
        case .open(let handle): unsafe sqlite3_get_autocommit(handle) == 0 ? .inTransaction : .autocommit
        case .closed: .autocommit
        }
    }

    /// Finalises every cached statement and closes the handle. Idempotent.
    package func close() {
        guard case .open(let handle) = unsafe lifecycle else {
            return
        }
        for (sql, statement) in cache {
            statement.finalize()
            counting.cachedStatementReleased(sql)
        }
        cache.removeAll()
        unsafe lifecycle = .closed(finalPageRequests: unsafe SQLiteConnection.pageRequests(of: handle))
        unsafe sqlite3_close_v2(handle)
        walObserver = nil
        counting.connectionClosed()
        #if DEBUG
            OpenConnectionLedger.closed(ObjectIdentifier(self))
        #endif
    }

    /// Closes the handle if `close()` did not run.
    deinit {
        close()
    }

    /// Calls the variadic `sqlite3_db_config` for an option of the "int int*" form.
    ///
    /// Swift does not import C variadic functions, so the symbol is resolved with `dlsym` and called through a
    /// fixed-arity function type that places the two variadic arguments exactly where the platform's
    /// variadic calling convention expects them (`DatabaseConfigCall`). The value SQLite writes back through the
    /// `int*` is the option's state after the call, which the store probes compare (DC 2.1). The out-value starts
    /// outside the two states SQLite writes, so a call that leaves it unwritten is `SQLITE_INTERNAL` rather than a
    /// state the probe would trust.
    private func callDatabaseConfig(_ option: Int32, value: Int32) throws(SQLiteFailure) -> SQLiteSwitch {
        let handle = try unsafe openHandle()
        guard let symbol = unsafe dlsym(UnsafeMutableRawPointer(bitPattern: -2), "sqlite3_db_config") else {
            throw SQLiteFailure(
                extendedCode: SQLITE_MISUSE, systemError: .none, message: "sqlite3_db_config is not exported")
        }
        let function = unsafe unsafeBitCast(symbol, to: DatabaseConfigCall.Function.self)
        var reported: Int32 = -1
        let status = unsafe DatabaseConfigCall.invoke(function, handle, option, value, &reported)
        guard status == SQLITE_OK else {
            throw unsafe SQLiteConnection.failure(of: handle, status: status)
        }
        switch reported {
        case 0:
            return .off
        case 1:
            return .on
        default:
            throw SQLiteFailure(
                extendedCode: SQLITE_INTERNAL, systemError: .none,
                message: "sqlite3_db_config reported \(reported) for option \(option) instead of 0 or 1")
        }
    }

    /// The pages the pager of `handle` served from its cache plus those it read, since the connection opened.
    private static func pageRequests(of handle: OpaquePointer) -> Int64 {
        var hits: Int64 = 0
        var misses: Int64 = 0
        var highwater: Int64 = 0
        _ = unsafe sqlite3_db_status64(handle, SQLITE_DBSTATUS_CACHE_HIT, &hits, &highwater, 0)
        _ = unsafe sqlite3_db_status64(handle, SQLITE_DBSTATUS_CACHE_MISS, &misses, &highwater, 0)
        return hits &+ misses
    }

    /// The handle, or `misuse` once the connection is closed; internal so the FTS5 bridge registers on it.
    func openHandle() throws(SQLiteFailure) -> OpaquePointer {
        switch unsafe lifecycle {
        case .open(let handle):
            return unsafe handle
        case .closed:
            throw SQLiteFailure(extendedCode: SQLITE_MISUSE, systemError: .none, message: "the connection is closed")
        }
    }

    /// The classified failure SQLite recorded on `handle` for a call that returned `status`.
    static func failure(of handle: OpaquePointer, status: Int32) -> SQLiteFailure {
        let extended = unsafe sqlite3_extended_errcode(handle)
        let code = extended & 0xFF == status & 0xFF ? extended : status
        let errno = unsafe sqlite3_system_errno(handle)
        let message = unsafe sqlite3_errmsg(handle).map { unsafe String(cString: $0) } ?? "no message"
        return SQLiteFailure(extendedCode: code, systemError: errno == 0 ? .none : .errno(errno), message: message)
    }
}

/// Which database of a connection a commit's frames went to: the connection's own file, or a file attached to it (the
/// search file, attached as `search`, search engine options 4.1). SQLite calls the WAL hook once per database a
/// transaction wrote, after the commit.
package enum WALSchema: Sendable, Hashable {
    /// The connection's own file.
    case main
    /// The file attached under this schema name.
    case attached(String)
}

/// The number of frames a write-ahead log holds, as `sqlite3_wal_hook` reports it after a commit.
package struct WALFrameCount: Sendable, Hashable, Comparable {
    /// The frames.
    package let frames: Int64

    /// A count of `frames`.
    package init(frames: Int64) {
        self.frames = frames
    }

    /// Orders by frames.
    package static func < (lhs: WALFrameCount, rhs: WALFrameCount) -> Bool { lhs.frames < rhs.frames }
}

/// The closure a connection's WAL hook calls, boxed so SQLite can hold it as its context pointer.
///
/// Not `Sendable`: SQLite calls the hook on the committing thread, inside the `sqlite3_step` of the commit, which
/// is the connection's own serial executor, so the ledger it adds to is never shared across threads.
private final class WALCommitObserver {
    /// The observer.
    private let observer: @Sendable (WALSchema, WALFrameCount) -> Void
    /// The connection's work counters, which count each observed commit.
    private let ledger: SQLiteWorkLedger

    /// Boxes `observer`, counting commits in `ledger`.
    init(_ observer: @escaping @Sendable (WALSchema, WALFrameCount) -> Void, ledger: SQLiteWorkLedger) {
        self.observer = observer
        self.ledger = ledger
    }

    /// Counts a commit to the connection's own file and reports `frames` of `schema`; a commit to an attached file
    /// is reported but not counted, so `commitCount` keeps meaning commits of this connection's file.
    func committed(_ schema: WALSchema, _ frames: Int32) {
        if schema == .main {
            ledger.commits &+= 1
        }
        observer(schema, WALFrameCount(frames: Int64(frames)))
    }
}

/// The C function `sqlite3_wal_hook` calls after a commit: forwards the frame count to the connection's
/// observer and reports success, which SQLite requires of the hook.
private func walCommitCallback(
    _ context: UnsafeMutableRawPointer?, _ connection: OpaquePointer?, _ database: UnsafePointer<CChar>?, _ frames: Int32
) -> Int32 {
    guard let context = unsafe context else {
        return SQLITE_OK
    }
    let name = unsafe database.map { unsafe String(cString: $0) } ?? "main"
    let schema = name == "main" ? WALSchema.main : .attached(name)
    unsafe Unmanaged<WALCommitObserver>.fromOpaque(context).takeUnretainedValue().committed(schema, frames)
    return SQLITE_OK
}

/// Which VFS a connection opens its file on.
package enum SQLiteFileSystem: Sendable, Hashable {
    /// The process's default: the unix VFS in production, the test VFS in test processes.
    case processDefault
    /// The plain unix VFS, whatever the default is: the reference a test of the test VFS compares it with.
    case unix
    /// The sealed-page layer over the default (DC 2.8): for a connection that attaches a sealed file. Its own files
    /// must be registered clear first; every file not registered is refused.
    case sealedPages
}

/// How a connection opens its file.
package enum SQLiteOpenMode: Sendable, Equatable {
    /// Read and write, creating the file when it does not exist.
    case createIfMissing
    /// Read and write an existing file; a missing file fails with `cannotOpen`.
    case existingOnly
    /// Read only: the file descriptor cannot write the file. A write-ahead-log file must also have its `-wal` file
    /// (SQLite creates the `-shm` itself), or the first read fails with `cannotOpen`.
    case readOnly

    /// The `sqlite3_open_v2` flags.
    var flags: Int32 {
        let shared = SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_EXRESCODE
        return switch self {
        case .createIfMissing: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | shared
        case .existingOnly: SQLITE_OPEN_READWRITE | shared
        case .readOnly: SQLITE_OPEN_READONLY | shared
        }
    }
}

/// Whether a connection's main database was opened for writing (`SQLiteConnection.fileAccess()`).
package enum SQLiteFileAccess: Sendable, Equatable {
    /// Opened with `SQLITE_OPEN_READONLY`.
    case readOnly
    /// Opened with `SQLITE_OPEN_READWRITE`.
    case readWrite
}

/// The per-connection switches of `sqlite3_db_config` that Fabric sets (DC 2.1).
package enum SQLiteConnectionOption: Sendable, Hashable, CaseIterable {
    /// `SQLITE_DBCONFIG_DQS_DML`: double-quoted string literals in DML (Fabric: off, backbone F7).
    case doubleQuotedStringsInDML
    /// `SQLITE_DBCONFIG_DQS_DDL`: double-quoted string literals in DDL (Fabric: off).
    case doubleQuotedStringsInDDL
    /// `SQLITE_DBCONFIG_DEFENSIVE`: the schema and shadow tables cannot be corrupted through SQL (Fabric: on).
    case defensive
    /// `SQLITE_DBCONFIG_TRUSTED_SCHEMA`: functions with side effects may run from the schema (Fabric: off).
    case trustedSchema
    /// `SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE`: closing the last connection does not checkpoint the WAL into the
    /// database file (Fabric: on for every connection that must never write the file).
    case noCheckpointOnClose

    /// The option code.
    var code: Int32 {
        switch self {
        case .doubleQuotedStringsInDML: SQLITE_DBCONFIG_DQS_DML
        case .doubleQuotedStringsInDDL: SQLITE_DBCONFIG_DQS_DDL
        case .defensive: SQLITE_DBCONFIG_DEFENSIVE
        case .trustedSchema: SQLITE_DBCONFIG_TRUSTED_SCHEMA
        case .noCheckpointOnClose: SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE
        }
    }
}

/// The run-time limits of `sqlite3_limit` that Fabric adjusts.
package enum SQLiteLimit: Sendable, Hashable, CaseIterable {
    /// `SQLITE_LIMIT_LENGTH`: the largest string or blob in bytes; a larger bound value fails with `tooBig`.
    case length

    /// The limit category code.
    var code: Int32 {
        switch self {
        case .length: SQLITE_LIMIT_LENGTH
        }
    }
}

/// The state of a connection switch.
package enum SQLiteSwitch: Sendable, Hashable {
    /// Enabled.
    case on
    /// Disabled.
    case off

    /// The integer `sqlite3_db_config` takes.
    var argument: Int32 {
        switch self {
        case .on: 1
        case .off: 0
        }
    }
}

/// Whether a connection is inside an explicit transaction.
package enum SQLiteTransactionState: Sendable, Equatable {
    /// No transaction is open (autocommit mode).
    case autocommit
    /// `BEGIN` ran and neither `COMMIT` nor `ROLLBACK` has ended it yet.
    case inTransaction
}

/// Whether a connection has been closed.
@unsafe private enum ConnectionLifecycle {
    /// Usable, with this handle.
    case open(OpaquePointer)
    /// `close()` ran, when the pager had served this many page requests (the handle's counters are gone).
    case closed(finalPageRequests: Int64)
}

/// The fixed-arity call of the variadic `sqlite3_db_config` for options of the "int int*" form.
///
/// On arm64 Darwin every variadic argument is passed on the stack in its own 8-byte slot, while the named
/// arguments use registers: six padding arguments fill the remaining argument registers so that the value
/// (widened to 8 bytes, read back as an `int` from the low half of its slot) and the pointer land in the first
/// two stack slots, where `va_arg` reads them. On x86_64 variadic arguments use the ordinary registers, so the
/// plain four-argument form matches.
private enum DatabaseConfigCall {
    #if arch(arm64)
        /// The C function type the symbol is called through.
        typealias Function =
            @convention(c) (
                OpaquePointer, Int32, Int, Int, Int, Int, Int, Int, Int64, UnsafeMutablePointer<Int32>
            ) -> Int32

        /// Calls `function` with the option, the value and the out-pointer for the resulting state.
        static func invoke(
            _ function: Function, _ handle: OpaquePointer, _ option: Int32, _ value: Int32,
            _ reported: UnsafeMutablePointer<Int32>
        ) -> Int32 {
            unsafe function(handle, option, 0, 0, 0, 0, 0, 0, Int64(value), reported)
        }
    #else
        /// The C function type the symbol is called through.
        typealias Function = @convention(c) (OpaquePointer, Int32, Int32, UnsafeMutablePointer<Int32>) -> Int32

        /// Calls `function` with the option, the value and the out-pointer for the resulting state.
        static func invoke(
            _ function: Function, _ handle: OpaquePointer, _ option: Int32, _ value: Int32,
            _ reported: UnsafeMutablePointer<Int32>
        ) -> Int32 {
            unsafe function(handle, option, value, reported)
        }
    #endif
}
