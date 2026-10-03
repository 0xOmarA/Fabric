internal import FabricSQLite
internal import Foundation

extension StoreFailure {
    /// The one mapping from a SQLite result code to a `StoreFailure` (backbone 5.2, DC 2.3).
    ///
    /// Codes that only a Fabric bug or a broken environment can produce (a syntax error, misuse, a file that
    /// cannot be opened) have no case of their own in the frozen `StoreFailure`; they map to `io` with their
    /// extended code, whose policy (retry with backoff, then `StorageHealth.ioFailure`) keeps them visible
    /// without ever treating data as absent or deleting anything. An I/O failure or a failed open whose system
    /// error is `ENOSPC` (SQLite reports `SQLITE_CANTOPEN` when it cannot create a file on a full disk) is
    /// `diskFull`.
    init(_ failure: SQLiteFailure) {
        switch failure.code {
        case .busy, .locked:
            self = .busy
        case .full:
            self = .diskFull
        case .ioError, .cannotOpen:
            self = failure.systemError == .errno(ENOSPC) ? .diskFull : .io(code: failure.extendedCode)
        case .corrupt, .notADatabase:
            self = .corrupt
        case .corruptVirtualTable:
            self = .corruptProjection(.searchIndex)
        case .constraint:
            self = .constraint(ConstraintName(kind: ConstraintKind(extendedCode: failure.extendedCode), detail: failure.message))
        case .error, .internalError, .permission, .abort, .noMemory, .readOnly, .interrupted, .notFound, .lockProtocol,
            .empty, .schemaChanged, .tooBig, .mismatch, .misuse, .noLargeFileSupport, .authorization, .format, .range,
            .unknown:
            self = .io(code: failure.extendedCode)
        }
    }
}

extension ConstraintKind {
    /// The kind behind an extended `SQLITE_CONSTRAINT_*` code.
    init(extendedCode: Int32) {
        self =
            switch extendedCode {
            case 1555, 2067: .unique
            case 1299: .notNull
            case 275: .check
            case 787: .foreignKey
            case 3091: .datatype
            default: .other(extendedCode: extendedCode)
            }
    }
}

extension StoredValueKind {
    /// The kind of a SQLite storage class.
    init(_ storageClass: SQLiteStorageClass) {
        self =
            switch storageClass {
            case .integer: .integer
            case .real: .real
            case .text: .text
            case .blob: .blob
            case .null: .null
            }
    }
}
