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
    /// The connection's step count when the snapshot began, from which `statementSteps` counts.
    private let stepsAtBegin: Int64
    /// The connection's page requests when the snapshot began, from which `pageRequests` counts.
    private let pagesAtBegin: Int64
    /// The store's read tally (`StoreReadWork`), which each statement of the snapshot adds itself, its steps and its
    /// rows to (`counted(rows:_:)`).
    private let work: StoreReadWork
    /// The SQLite virtual-machine steps every statement of this snapshot ran so far: the work of a read, which
    /// Law 11 bounds by what the read returns rather than by the room or the store. Tests compare it across store
    /// sizes (docs/TESTING.md rule 4), as `WriteTransaction.statementSteps` does for writes; it decides nothing.
    /// Steps of earlier snapshots on the same pooled connection are not included.
    package var statementSteps: Int64 {
        connection.virtualMachineSteps &- stepsAtBegin
    }

    /// The pager's page requests (cache hits and misses) of this snapshot so far, over every file the connection has
    /// attached: the work of reads that statement steps do not show, such as FTS5's own reads of its index. Counted
    /// like `statementSteps`, it decides nothing.
    package var pageRequests: Int64 {
        connection.pageRequests &- pagesAtBegin
    }

    /// A snapshot on `connection`, which the reader has just begun at `version`, counting its queries in `work`.
    init(version: StoreVersion, connection: SQLiteConnection, sealing: any SealingKeyProvider, work: StoreReadWork) {
        self.version = version
        self.connection = connection
        self.sealing = sealing
        self.work = work
        stepsAtBegin = connection.virtualMachineSteps
        pagesAtBegin = connection.pageRequests
    }

    /// Runs a query against the snapshot.
    package func query<S: StoreQuery>(_ statement: S, _ bindings: S.Bindings) throws(StoreFailure) -> [S.Row] {
        try counted(rows: \.count) { connection throws(StoreFailure) in try StatementRunner.rows(statement, bindings, on: connection) }
    }

    /// Runs `statement`, one statement on the snapshot's connection, and adds it to the store's read tally with the
    /// steps it took and the `rows` its value holds. Every statement a snapshot runs goes through here (the queries,
    /// the interning lookups, the migration-job reads), so the tally of `StoreReadWork` counts all of a read's work.
    func counted<Value>(rows: (Value) -> Int, _ statement: (SQLiteConnection) throws(StoreFailure) -> Value) throws(StoreFailure) -> Value {
        let stepsBefore = connection.virtualMachineSteps
        let value = try statement(connection)
        work.record(steps: connection.virtualMachineSteps &- stepsBefore, rows: rows(value))
        return value
    }

    /// Opens a value sealed for this row of this column; a value moved from another row is `corruptRow`.
    package func unseal(_ blob: SealedBlob, column: SealedColumn, rowKey: [UInt8]) throws(StoreFailure) -> [UInt8] {
        try SealingCodec.unseal(blob, column: column, rowKey: rowKey, with: sealing)
    }
}
