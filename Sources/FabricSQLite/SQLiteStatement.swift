internal import SQLite3

/// One prepared statement of a `SQLiteConnection`.
///
/// Not `Sendable`, like its connection. Parameters are bound by 1-based index from typed `SQLiteValue`s and
/// columns are read back the same way, so no value ever travels through a string.
@safe package final class SQLiteStatement {
    /// The prepared statement.
    private let handle: OpaquePointer
    /// The connection it was prepared on, for error details.
    private let connection: OpaquePointer
    /// Whether `finalize()` already ran.
    private var finalized: StatementLifecycle = .live

    /// Wraps a statement prepared on `connection`.
    init(handle: OpaquePointer, connection: OpaquePointer) {
        unsafe self.handle = handle
        unsafe self.connection = connection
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
    package func step() throws(SQLiteFailure) -> SQLiteStepResult {
        try ensureLive()
        let status = unsafe sqlite3_step(handle)
        switch status {
        case SQLITE_ROW:
            return .row
        case SQLITE_DONE:
            return .done
        default:
            throw unsafe SQLiteConnection.failure(of: connection, status: status)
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
    package func reset() throws(SQLiteFailure) {
        try ensureLive()
        let status = unsafe sqlite3_reset(handle)
        unsafe sqlite3_clear_bindings(handle)
        guard status == SQLITE_OK else {
            throw unsafe SQLiteConnection.failure(of: connection, status: status)
        }
    }

    /// Releases the statement. Idempotent; called by the connection on close and by `deinit`.
    func finalize() {
        guard case .live = finalized else {
            return
        }
        finalized = .finalized
        unsafe sqlite3_finalize(handle)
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
    private func bindText(_ text: String, at index: Int32) -> Int32 {
        let utf8 = Array(text.utf8)
        let terminated = utf8 + [0]
        return terminated.withUnsafeBufferPointer { buffer in
            unsafe buffer.withMemoryRebound(to: CChar.self) { characters in
                unsafe sqlite3_bind_text(
                    handle, index, characters.baseAddress, Int32(utf8.count), SQLiteStatement.transient)
            }
        }
    }

    /// Binds bytes; an empty array binds a zero-length blob rather than `NULL`.
    private func bindBlob(_ bytes: [UInt8], at index: Int32) -> Int32 {
        guard !bytes.isEmpty else {
            return unsafe sqlite3_bind_zeroblob(handle, index, 0)
        }
        return bytes.withUnsafeBytes { buffer in
            unsafe sqlite3_bind_blob(handle, index, buffer.baseAddress, Int32(buffer.count), SQLiteStatement.transient)
        }
    }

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

/// Whether a statement has been finalised.
private enum StatementLifecycle {
    /// Usable.
    case live
    /// `sqlite3_finalize` ran.
    case finalized
}
