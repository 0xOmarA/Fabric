/// A failed SQLite call, with its result code classified once (DC 2.3).
///
/// FabricSQLite knows nothing of Fabric's failure policy; it only names what SQLite reported. FabricStore
/// turns every `SQLiteFailure` into exactly one `StoreFailure` in a single function, so classification
/// happens at one boundary (backbone 5.2, B5).
package struct SQLiteFailure: Error, Sendable, Equatable {
    /// The primary result code, classified.
    package let code: SQLiteResultCode
    /// The extended result code as SQLite reported it (for example 267 for `SQLITE_CORRUPT_VTAB`).
    package let extendedCode: Int32
    /// The operating-system error behind an I/O failure, when SQLite recorded one.
    package let systemError: SQLiteSystemError
    /// SQLite's English message; never shown to the user, logged `.private` at most.
    package let message: String

    /// A failure as SQLite reported it.
    package init(extendedCode: Int32, systemError: SQLiteSystemError, message: String) {
        self.code = SQLiteResultCode(primary: extendedCode & 0xFF, extended: extendedCode)
        self.extendedCode = extendedCode
        self.systemError = systemError
        self.message = message
    }
}

/// The operating-system error number SQLite recorded with a failure (`sqlite3_system_errno`).
package enum SQLiteSystemError: Sendable, Equatable {
    /// SQLite recorded no system error.
    case none
    /// The `errno` value of the failed system call.
    case errno(Int32)
}

/// SQLite's primary result codes, one case each, plus the extended corruption code DC 2.3 singles out.
package enum SQLiteResultCode: Sendable, Equatable {
    /// `SQLITE_ERROR` (1): a generic SQL error, such as a syntax error or a missing table.
    case error
    /// `SQLITE_INTERNAL` (2).
    case internalError
    /// `SQLITE_PERM` (3): access permission denied.
    case permission
    /// `SQLITE_ABORT` (4).
    case abort
    /// `SQLITE_BUSY` (5): the database file is locked by another connection.
    case busy
    /// `SQLITE_LOCKED` (6): a table is locked within this connection's shared cache.
    case locked
    /// `SQLITE_NOMEM` (7).
    case noMemory
    /// `SQLITE_READONLY` (8): a write on a read-only connection or file.
    case readOnly
    /// `SQLITE_INTERRUPT` (9).
    case interrupted
    /// `SQLITE_IOERR` (10) and its extended codes.
    case ioError
    /// `SQLITE_CORRUPT` (11) and its extended codes other than `SQLITE_CORRUPT_VTAB`.
    case corrupt
    /// `SQLITE_CORRUPT_VTAB` (267): a virtual table (FTS5) found its shadow tables damaged (DC D15).
    case corruptVirtualTable
    /// `SQLITE_NOTFOUND` (12).
    case notFound
    /// `SQLITE_FULL` (13): the disk is full.
    case full
    /// `SQLITE_CANTOPEN` (14).
    case cannotOpen
    /// `SQLITE_PROTOCOL` (15).
    case lockProtocol
    /// `SQLITE_EMPTY` (16).
    case empty
    /// `SQLITE_SCHEMA` (17).
    case schemaChanged
    /// `SQLITE_TOOBIG` (18).
    case tooBig
    /// `SQLITE_CONSTRAINT` (19) and its extended codes.
    case constraint
    /// `SQLITE_MISMATCH` (20).
    case mismatch
    /// `SQLITE_MISUSE` (21).
    case misuse
    /// `SQLITE_NOLFS` (22).
    case noLargeFileSupport
    /// `SQLITE_AUTH` (23).
    case authorization
    /// `SQLITE_FORMAT` (24).
    case format
    /// `SQLITE_RANGE` (25): a parameter index out of range.
    case range
    /// `SQLITE_NOTADB` (26): the file is not a database (a damaged header).
    case notADatabase
    /// A primary code this build does not know, kept with its value.
    case unknown(Int32)

    /// Classifies a primary code, using the extended code only where DC 2.3 distinguishes it.
    init(primary: Int32, extended: Int32) {
        self =
            switch primary {
            case 1: .error
            case 2: .internalError
            case 3: .permission
            case 4: .abort
            case 5: .busy
            case 6: .locked
            case 7: .noMemory
            case 8: .readOnly
            case 9: .interrupted
            case 10: .ioError
            case 11: extended == SQLiteResultCode.corruptVirtualTableCode ? .corruptVirtualTable : .corrupt
            case 12: .notFound
            case 13: .full
            case 14: .cannotOpen
            case 15: .lockProtocol
            case 16: .empty
            case 17: .schemaChanged
            case 18: .tooBig
            case 19: .constraint
            case 20: .mismatch
            case 21: .misuse
            case 22: .noLargeFileSupport
            case 23: .authorization
            case 24: .format
            case 25: .range
            case 26: .notADatabase
            default: .unknown(primary)
            }
    }

    /// `SQLITE_CORRUPT_VTAB`: `SQLITE_CORRUPT | (1 << 8)`.
    static let corruptVirtualTableCode: Int32 = 267
}
