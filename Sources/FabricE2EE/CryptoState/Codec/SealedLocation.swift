package import FabricStore

/// Where one sealed crypto value lives: its column and the row key its associated data binds (DC 2.4).
///
/// Each repository derives the row key from the row's primary key (or, for `inbound_megolm`, from its
/// unique `session_id`, which is known before SQLite assigns `session_nid`), so a sealed blob copied into
/// another row or column fails authentication instead of decrypting to plausible state.
///
/// ```swift
/// let location = OlmSessionStore.stateLocation(of: session.sessionId)
/// ```
package struct SealedLocation: Sendable, Hashable {
    /// The sealed column.
    package let column: SealedColumn
    /// The row key bound into the associated data.
    package let rowKey: [UInt8]

    /// A location in `table.column` of module `e2ee` for the row whose key encodes to `rowKey`.
    init(table: String, column: String, rowKey: [UInt8]) {
        self.column = SealedColumn(module: .e2ee, table: table, column: column)
        self.rowKey = rowKey
    }

    /// The `corruptRow` failure for a value at this location whose plaintext does not decode.
    func corrupt() -> StoreFailure {
        .corruptRow(RowLocation(module: column.module, column: "\(column.table).\(column.column)", defect: .sealedFormat))
    }
}

/// Row keys of the single-row and integer-keyed tables, encoded the same way everywhere.
enum RowKey {
    /// The key of a table that holds exactly one row (`id = 1`).
    static let singleton: [UInt8] = integer(1)

    /// A big-endian eight-byte integer key.
    static func integer(_ value: Int64) -> [UInt8] {
        (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    }

    /// The UTF-8 bytes of a text key.
    static func text(_ value: String) -> [UInt8] {
        Array(value.utf8)
    }
}
