internal import FabricSQLite

/// A consistent read-only snapshot on a reader connection (any process, backbone 2.3).
///
/// Built with the store's `SealingKeyProvider`, so a snapshot unseals sealed columns through the same codec
/// as the writer (DC 22, row 22.8).
package struct ReadTransaction: ~Copyable {
    /// The store version the snapshot shows.
    package let version: StoreVersion
    /// The reader connection, inside its read transaction.
    let connection: SQLiteConnection
    /// The source of the sealing key.
    let sealing: any SealingKeyProvider

    /// A snapshot on `connection`, which the reader has just begun at `version`.
    init(version: StoreVersion, connection: SQLiteConnection, sealing: any SealingKeyProvider) {
        self.version = version
        self.connection = connection
        self.sealing = sealing
    }

    /// Runs a query against the snapshot.
    package func query<S: StoreQuery>(_ statement: S, _ bindings: S.Bindings) throws(StoreFailure) -> [S.Row] {
        try StatementRunner.rows(statement, bindings, on: connection)
    }

    /// Opens a value sealed for this row of this column; a value moved from another row is `corruptRow`.
    package func unseal(_ blob: SealedBlob, column: SealedColumn, rowKey: [UInt8]) throws(StoreFailure) -> [UInt8] {
        try SealingCodec.unseal(blob, column: column, rowKey: rowKey, with: sealing)
    }
}
