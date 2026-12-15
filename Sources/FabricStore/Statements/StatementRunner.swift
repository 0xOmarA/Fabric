internal import FabricSQLite

/// Runs statements on a connection: the one place FabricStore binds, steps and decodes (DC 2.2).
///
/// Every SQLite failure leaves here as a `StoreFailure`, so callers above never see a result code.
enum StatementRunner {
    /// Runs a statement to completion, discarding any rows it returns.
    static func run<Statement: StoreStatement>(
        _ statement: Statement, _ bindings: Statement.Bindings, on connection: SQLiteConnection
    ) throws(StoreFailure) {
        let prepared = try bound(statement, bindings, on: connection)
        do throws(StoreFailure) {
            while try step(prepared) == .row {}
        } catch {
            // A busy step can leave a cached write in progress even after ROLLBACK. End it
            // now or the next transaction cannot commit, even if it only reads.
            try? prepared.reset()
            throw error
        }
    }

    /// Runs a single-row insert and returns the rowid it assigned, read from the connection right after the step.
    ///
    /// The alternative, `RETURNING`, makes SQLite treat the insert as a multi-row write with a statement journal,
    /// whose cost inside a savepoint grows with everything the savepoint has written (see `InternInsertStatement`).
    static func insert<Statement: StoreStatement>(
        _ statement: Statement, _ bindings: Statement.Bindings, on connection: SQLiteConnection
    ) throws(StoreFailure) -> Int64 {
        try run(statement, bindings, on: connection)
        do {
            return try connection.lastInsertedRowID()
        } catch {
            throw StoreFailure(error)
        }
    }

    /// Runs a query and decodes every row it returns.
    ///
    /// A row that does not decode ends the statement before the failure leaves: a cached statement left between two
    /// rows keeps its connection's read snapshot open after the transaction's `ROLLBACK`, so every later read on that
    /// connection saw the store as it was at the failure, never a commit made since (a call intake that retried after
    /// a row it could not read kept reading that row long after it was repaired).
    static func rows<Query: StoreQuery>(
        _ query: Query, _ bindings: Query.Bindings, on connection: SQLiteConnection
    ) throws(StoreFailure) -> [Query.Row] {
        let prepared = try bound(query, bindings, on: connection)
        var rows: [Query.Row] = []
        do throws(StoreFailure) {
            while try step(prepared) == .row {
                rows.append(try Query.Row(row: RowCursor(statement: prepared, module: query.module)))
            }
        } catch {
            try? prepared.reset()
            throw error
        }
        return rows
    }

    /// Runs SQL text that returns no rows (pragmas, DDL, transaction control).
    static func script(_ sql: String, on connection: SQLiteConnection) throws(StoreFailure) {
        do {
            try connection.execute(sql)
        } catch {
            throw StoreFailure(error)
        }
    }

    /// The value of a pragma or one-row query, read from its first column.
    static func scalar(_ sql: String, on connection: SQLiteConnection) throws(StoreFailure) -> SQLiteValue {
        do {
            let statement = try connection.prepareUncached(sql)
            guard try statement.step() == .row else {
                return .null
            }
            return statement.column(at: 0)
        } catch {
            throw StoreFailure(error)
        }
    }

    /// The cached statement for `statement` with every parameter bound.
    private static func bound<Statement: StoreStatement>(
        _ statement: Statement, _ bindings: Statement.Bindings, on connection: SQLiteConnection
    ) throws(StoreFailure) -> SQLiteStatement {
        let prepared: SQLiteStatement
        do {
            prepared = try connection.prepared(statement.sql.description)
        } catch {
            throw StoreFailure(error)
        }
        var cursor = BindingCursor(statement: prepared)
        try bindings.bind(to: &cursor)
        guard cursor.boundCount == prepared.parameterCount else {
            throw .constraint(
                ConstraintName(
                    kind: .storeInvariant,
                    detail: "\(statement.module) statement binds \(cursor.boundCount) of \(prepared.parameterCount) parameters"))
        }
        return prepared
    }

    /// One step, classified.
    private static func step(_ statement: SQLiteStatement) throws(StoreFailure) -> SQLiteStepResult {
        do {
            return try statement.step()
        } catch {
            throw StoreFailure(error)
        }
    }
}

/// A one-column row decodes to `Int64`, for queries that select a single value.
extension Int64: SQLRowDecodable {
    /// The integer in the first column.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        self = try row.int64(0)
    }
}

/// A one-column row decodes to `String`, for queries that select a single value.
extension String: SQLRowDecodable {
    /// The text in the first column.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        self = try row.text(0)
    }
}

/// A one-column row decodes to `[UInt8]`, for queries that select a single blob.
extension Array: SQLRowDecodable where Element == UInt8 {
    /// The bytes in the first column.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        self = try row.blob(0)
    }
}
