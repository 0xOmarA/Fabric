/// One SQLite value as bound to a parameter or read from a result column.
///
/// SQLite has five storage classes; this enum is their one Swift representation, so binding and decoding
/// never go through strings. `null` exists only because SQL has it: FabricStore binds it solely for columns
/// whose Swift side is an `Optional` whose absence is certain (backbone 0.2).
package enum SQLiteValue: Sendable, Equatable {
    /// A 64-bit signed integer (`INTEGER`).
    case integer(Int64)
    /// An IEEE double (`REAL`).
    case real(Double)
    /// UTF-8 text (`TEXT`), compared by bytes under the `BINARY` collation.
    case text(String)
    /// Bytes (`BLOB`); an empty array binds a zero-length blob, never `NULL`.
    case blob([UInt8])
    /// SQL `NULL`.
    case null

    /// The storage class of the value, used in decoding failures.
    package var storageClass: SQLiteStorageClass {
        switch self {
        case .integer: .integer
        case .real: .real
        case .text: .text
        case .blob: .blob
        case .null: .null
        }
    }
}

/// The five SQLite storage classes, named without their payloads.
package enum SQLiteStorageClass: Sendable, Hashable, CaseIterable {
    /// `INTEGER`.
    case integer
    /// `REAL`.
    case real
    /// `TEXT`.
    case text
    /// `BLOB`.
    case blob
    /// `NULL`.
    case null
}

/// What one call to `sqlite3_step` produced.
package enum SQLiteStepResult: Sendable, Equatable {
    /// A result row is available for reading.
    case row
    /// The statement finished.
    case done
}
