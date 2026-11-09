internal import FabricSQLite

/// A transaction on a shared (non-fenced) database (backbone 3.1).
///
/// Unlike `WriteTransaction` there is no fence, no dirty set and no projection: these databases hold no
/// derived values, and their writers coordinate through primary keys and compare-and-set rows instead.
package struct DatabaseTransaction: ~Copyable {
    /// The connection, inside its transaction.
    let connection: SQLiteConnection
    /// The sealing key source.
    let sealing: DatabaseSealing

    /// A transaction on `connection`.
    init(connection: SQLiteConnection, sealing: DatabaseSealing) {
        self.connection = connection
        self.sealing = sealing
    }

    /// Runs one statement.
    package mutating func execute<S: StoreStatement>(_ statement: S, _ bindings: S.Bindings) throws(StoreFailure) {
        try StatementRunner.run(statement, bindings, on: connection)
    }

    /// Rows changed by the last statement (compare-and-set writers check it, backbone 3.1); a connection
    /// that can no longer answer throws its mapped failure instead of reporting that no row changed.
    package func changes() throws(StoreFailure) -> Int64 {
        do {
            return try connection.changes()
        } catch {
            throw StoreFailure(error)
        }
    }

    /// Runs a query.
    package func query<S: StoreQuery>(_ statement: S, _ bindings: S.Bindings) throws(StoreFailure) -> [S.Row] {
        try StatementRunner.rows(statement, bindings, on: connection)
    }

    /// Seals `plaintext` for one row of one sealed column.
    package func seal(_ plaintext: [UInt8], column: SealedColumn, rowKey: [UInt8]) throws(StoreFailure) -> SealedBlob {
        try SealingCodec.seal(plaintext, column: column, rowKey: rowKey, with: provider())
    }

    /// Opens a value sealed for this row of this column.
    package func unseal(_ blob: SealedBlob, column: SealedColumn, rowKey: [UInt8]) throws(StoreFailure) -> [UInt8] {
        try SealingCodec.unseal(blob, column: column, rowKey: rowKey, with: provider())
    }

    /// Seals `plaintext` for one row of one sealed column under `provider`'s key: the seal of a database whose rows are
    /// sealed with different keys (`DatabaseSealing.perRowKeys`).
    package func seal(_ plaintext: [UInt8], column: SealedColumn, rowKey: [UInt8], with provider: any SealingKeyProvider) throws(StoreFailure) -> SealedBlob {
        try SealingCodec.seal(plaintext, column: column, rowKey: rowKey, with: provider)
    }

    /// Opens a value sealed for this row of this column under `provider`'s key (`DatabaseSealing.perRowKeys`).
    package func unseal(_ blob: SealedBlob, column: SealedColumn, rowKey: [UInt8], with provider: any SealingKeyProvider) throws(StoreFailure) -> [UInt8] {
        try SealingCodec.unseal(blob, column: column, rowKey: rowKey, with: provider)
    }

    /// The provider, or the invariant failure of sealing in a database opened without one, or without naming the key in
    /// a database whose rows have their own.
    private func provider() throws(StoreFailure) -> any SealingKeyProvider {
        switch sealing {
        case .provider(let provider):
            provider
        case .notUsed:
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "sealing in a database without sealed columns"))
        case .perRowKeys:
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "sealing without the row's key in a database whose rows have their own"))
        }
    }
}
