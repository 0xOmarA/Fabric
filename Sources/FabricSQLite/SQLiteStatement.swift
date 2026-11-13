internal import SQLite3

/// One prepared statement of a `SQLiteConnection`.
///
/// Not `Sendable`, like its connection. Parameters are bound by 1-based index from typed `SQLiteValue`s and
/// columns are read back the same way, so no value ever travels through a string.
///
/// The statement reports its own work to its connection's ledger, so no caller can forget to count it: the first
/// step after a prepare or a reset starts a run and counts one execution, and the run's SQLite counters
/// (`SQLITE_STMTSTATUS_VM_STEP`, `FULLSCAN_STEP`, `SORT`, `AUTOINDEX`) join the ledger when the run ends, at its
/// last step (done or failed), at a reset or when the statement is finalised.
///
/// Safety: the `sqlite3_stmt*` lives from its prepare until `finalize()`, which runs once and before its connection
/// closes; text and blob columns are copied into Swift values before the next step, and bound text and blobs are passed
/// as `SQLITE_TRANSIENT`, so SQLite copies them before the bind returns.
@safe package final class SQLiteStatement {
    /// The prepared statement.
    private let handle: OpaquePointer
    /// The connection it was prepared on, for error details.
    private let connection: OpaquePointer
    /// The connection's work counters, which every run of this statement adds to.
    private let ledger: SQLiteWorkLedger
    /// Whether `finalize()` already ran.
    private var finalized: StatementLifecycle = .live
    /// Where the statement is in its run; the step that starts a run counts as one executed statement.
    private var run: StatementRun = .ready
    /// Where the statement is counted as live, from here until `finalize()` (backbone 6.4).
    private let counting: SQLiteCounting

    /// Wraps a statement prepared on `connection`, whose work joins `ledger` and which counts as live in `counting`.
    init(handle: OpaquePointer, connection: OpaquePointer, ledger: SQLiteWorkLedger, counting: SQLiteCounting) {
        unsafe self.handle = handle
        unsafe self.connection = connection
        self.ledger = ledger
        self.counting = counting
        counting.statementPrepared()
    }

    /// The number of parameters the SQL declares.
    package var parameterCount: Int32 {
        unsafe sqlite3_bind_parameter_count(handle)
    }

    /// The number of result columns.
    package var columnCount: Int32 {
        unsafe sqlite3_column_count(handle)
    }

    /// Whether the statement leaves the database unchanged (`sqlite3_stmt_readonly`).
    package var access: SQLiteStatementAccess {
        unsafe sqlite3_stmt_readonly(handle) != 0 ? .readOnly : .writes
    }

    /// Binds `value` to the parameter at 1-based `index`.
    package func bind(_ value: SQLiteValue, at index: Int32) throws(SQLiteFailure) {
        try ensureLive()
        let status: Int32 =
            switch value {
            case .integer(let integer): unsafe sqlite3_bind_int64(handle, index, integer)
            case .real(let real): unsafe sqlite3_bind_double(handle, index, real)
            case .text(let text): bindText(text, at: index)
            case .blob(let bytes): bindBlob(bytes, at: index)
            case .null: unsafe sqlite3_bind_null(handle, index)
            }
        guard status == SQLITE_OK else {
            throw unsafe SQLiteConnection.failure(of: connection, status: status)
        }
    }

    /// Advances the statement by one row.
    ///
    /// Only the first step after a prepare or a reset counts an execution. A step after `done` or a failure
    /// starts nothing (this build of SQLite answers `misuse` until the statement is reset), so it counts none.
    package func step() throws(SQLiteFailure) -> SQLiteStepResult {
        try ensureLive()
        if case .ready = run {
            ledger.executedStatements &+= 1
            run = .running
            counting.runStarted { sqlText }
        }
        let status = unsafe sqlite3_step(handle)
        switch status {
        case SQLITE_ROW:
            return .row
        case SQLITE_DONE:
            endRun()
            return .done
        default:
            let failure = unsafe SQLiteConnection.failure(of: connection, status: status)
            endRun()
            throw failure
        }
    }

    /// The value of the result column at 0-based `index` in the current row.
    package func column(at index: Int32) -> SQLiteValue {
        switch unsafe sqlite3_column_type(handle, index) {
        case SQLITE_INTEGER:
            return .integer(unsafe sqlite3_column_int64(handle, index))
        case SQLITE_FLOAT:
            return .real(unsafe sqlite3_column_double(handle, index))
        case SQLITE_TEXT:
            let count = Int(unsafe sqlite3_column_bytes(handle, index))
            guard let start = unsafe sqlite3_column_text(handle, index) else {
                return .text("")
            }
            return .text(unsafe String(decoding: UnsafeBufferPointer(start: start, count: count), as: UTF8.self))
        case SQLITE_BLOB:
            let count = Int(unsafe sqlite3_column_bytes(handle, index))
            guard count > 0, let start = unsafe sqlite3_column_blob(handle, index) else {
                return .blob([])
            }
            let bytes = unsafe UnsafeRawBufferPointer(start: start, count: count)
            return .blob(unsafe Array(bytes))
        default:
            return .null
        }
    }

    /// The name of the result column at 0-based `index`, as the SQL names it.
    package func columnName(at index: Int32) -> String {
        unsafe sqlite3_column_name(handle, index).map { unsafe String(cString: $0) } ?? "column \(index)"
    }

    /// Resets the statement to run again and clears every binding.
    ///
    /// `sqlite3_reset` returns the error of the statement's last step when that step failed; that failure was
    /// already thrown by the step, so it is not thrown again here. Rethrowing it made the next use of a cached
    /// statement fail with its previous use's error, for example one more `SQLITE_CORRUPT_VTAB` after the FTS5
    /// index was rebuilt (W6.3, DC 14.8), or a constraint error replayed on an unrelated insert.
    package func reset() throws(SQLiteFailure) {
        try ensureLive()
        endRun()
        run = .ready
        _ = unsafe sqlite3_reset(handle)
        unsafe sqlite3_clear_bindings(handle)
    }

    /// Releases the statement. Idempotent; called by the connection on close and by `deinit`. A run left
    /// unfinished still adds its work to the ledger first.
    func finalize() {
        guard case .live = finalized else {
            return
        }
        endRun()
        finalized = .finalized
        unsafe sqlite3_finalize(handle)
        counting.statementFinalized()
    }

    /// Ends the current run: moves the statement's SQLite counters into the ledger (each is reset on read, so a
    /// later run counts only its own work). A reset makes the next step start a new run.
    ///
    /// `VM_STEP` is a deterministic measure of the rows SQLite visited, including rows a scan reads and discards;
    /// `FULLSCAN_STEP` counts the steps forward of full table scans, so an index seek adds none; `SORT` counts
    /// sort operations and `AUTOINDEX` the steps of the loops that fill automatic indexes.
    ///
    /// A run that was under way is reported to the counting's run log with its steps (CR-W13-145).
    private func endRun() {
        let steps = takeCounter(SQLITE_STMTSTATUS_VM_STEP)
        ledger.virtualMachineSteps &+= steps
        ledger.fullScanSteps &+= takeCounter(SQLITE_STMTSTATUS_FULLSCAN_STEP)
        ledger.sorts &+= takeCounter(SQLITE_STMTSTATUS_SORT)
        ledger.autoIndexSteps &+= takeCounter(SQLITE_STMTSTATUS_AUTOINDEX)
        if case .running = run {
            run = .finished
            counting.runEnded(steps: steps) { sqlText }
        }
    }

    /// The statement's SQL as it was prepared (`sqlite3_sql`), its key in a run log; SQLite keeps the text for every
    /// statement prepared with `sqlite3_prepare_v3`, so the fallback names only a statement SQLite lost it for.
    private var sqlText: String {
        unsafe sqlite3_sql(handle).map { unsafe String(cString: $0) } ?? "statement without SQL text"
    }

    /// One statement counter since its last read, resetting it (`sqlite3_stmt_status` with the reset flag).
    private func takeCounter(_ counter: Int32) -> Int64 {
        Int64(unsafe sqlite3_stmt_status(handle, counter, 1))
    }

    /// Finalises the statement if its connection did not.
    deinit {
        finalize()
    }

    /// Refuses a finalised statement with `misuse` instead of touching freed memory; the non-throwing
    /// accessors are reached only after a successful `step`, so they need no check of their own.
    private func ensureLive() throws(SQLiteFailure) {
        guard case .live = finalized else {
            throw SQLiteFailure(extendedCode: SQLITE_MISUSE, systemError: .none, message: "the statement is finalised")
        }
    }

    /// Binds UTF-8 text with an explicit byte length, so text containing NUL bytes stays intact.
    ///
    /// The 64-bit form takes the length as `sqlite3_uint64`, so no conversion can trap: text longer than
    /// `SQLITE_LIMIT_LENGTH` (or than 2 GiB) comes back from SQLite as `SQLITE_TOOBIG`, which `bind` throws.
    private func bindText(_ text: String, at index: Int32) -> Int32 {
        let utf8 = Array(text.utf8)
        let terminated = utf8 + [0]
        return terminated.withUnsafeBufferPointer { buffer in
            unsafe buffer.withMemoryRebound(to: CChar.self) { characters in
                unsafe sqlite3_bind_text64(
                    handle, index, characters.baseAddress, sqlite3_uint64(UInt(bitPattern: utf8.count)),
                    SQLiteStatement.transient, SQLiteStatement.utf8Encoding)
            }
        }
    }

    /// Binds bytes; an empty array binds a zero-length blob rather than `NULL`.
    ///
    /// Like `bindText`, the 64-bit form leaves an oversized blob to SQLite, which answers `SQLITE_TOOBIG`.
    private func bindBlob(_ bytes: [UInt8], at index: Int32) -> Int32 {
        guard !bytes.isEmpty else {
            return unsafe sqlite3_bind_zeroblob(handle, index, 0)
        }
        return bytes.withUnsafeBytes { buffer in
            unsafe sqlite3_bind_blob64(
                handle, index, buffer.baseAddress, sqlite3_uint64(UInt(bitPattern: buffer.count)),
                SQLiteStatement.transient)
        }
    }

    /// `SQLITE_UTF8` as the `unsigned char` encoding argument of `sqlite3_bind_text64`.
    private static let utf8Encoding = UInt8(truncatingIfNeeded: SQLITE_UTF8)

    /// `SQLITE_TRANSIENT`: SQLite copies the bound bytes before the call returns.
    private static var transient: sqlite3_destructor_type {
        unsafe unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    }
}

/// Whether a statement writes.
package enum SQLiteStatementAccess: Sendable, Equatable {
    /// The statement never changes the database.
    case readOnly
    /// The statement may change the database.
    case writes
}

/// Whether the next step of a statement starts a new run.
private enum StatementRun {
    /// Prepared or reset: the next step is the first of a new run.
    case ready
    /// Stepped at least once and not yet done, failed or reset.
    case running
    /// Done or failed; nothing runs until a reset.
    case finished
}

/// Whether a statement has been finalised.
private enum StatementLifecycle {
    /// Usable.
    case live
    /// `sqlite3_finalize` ran.
    case finalized
}
