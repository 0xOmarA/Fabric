internal import FabricCore
internal import FabricSQLite
internal import Foundation

/// The rows of every table of a store, read from one snapshot (backbone 6.4, CR-W13-70; docs/TESTING.md "Counters").
///
/// The tables come from `sqlite_schema`, so a table a later schema step adds is counted without a change here. A growth
/// check reads the counts after a warm-up and again after N operations or N simulated hours and asserts that the only
/// tables that moved are the append-only ones it allows, each by its exact expected delta; a table that grows by one
/// row per poll shows as a delta of N instead of hiding in a file size.
///
/// ```swift
/// let before = try await StoreRowCensus.rows(of: readers)
/// for _ in 0..<60 { try await engine.poll() }
/// #expect(try await StoreRowCensus.rows(of: readers).difference(from: before).excluding([:]).isEmpty)
/// ```
package enum StoreRowCensus {
    /// The rows of every table `snapshot` sees, by table name.
    package static func rows(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> StoreRowCounts {
        let connection = snapshot.connection
        var rows: [String: Int] = [:]
        for table in try tableNames(on: connection) {
            let quoted = "\"" + table.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            switch try StatementRunner.scalar("SELECT count(*) FROM \(quoted)", on: connection) {
            case .integer(let count):
                rows[table] = Int(clamping: count)
            case .real, .text, .blob, .null:
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "count(*) of \(table) is not an integer"))
            }
        }
        return StoreRowCounts(rows: rows)
    }

    /// The rows of every table of the store `readers` read, from one snapshot.
    package static func rows(of readers: ReaderPool) async throws(StoreFailure) -> StoreRowCounts {
        try await readers.read { snapshot throws(StoreFailure) in try rows(in: snapshot) }.value
    }

    /// The names of the store's tables, SQLite's own internal tables excluded.
    private static func tableNames(on connection: SQLiteConnection) throws(StoreFailure) -> [String] {
        var values: [SQLiteValue] = []
        do {
            let statement = try connection.prepareUncached(
                "SELECT name FROM sqlite_schema WHERE type = 'table' AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\' ORDER BY name")
            while try statement.step() == .row {
                values.append(statement.column(at: 0))
            }
        } catch {
            throw StoreFailure(error)
        }
        return try values.map { value throws(StoreFailure) in
            guard case .text(let name) = value else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a table name in sqlite_schema is not text"))
            }
            return name
        }
    }
}

/// The row count of each table of one store at one snapshot (backbone 6.4).
package struct StoreRowCounts: Sendable, Equatable {
    /// Rows by table name.
    package let rows: [String: Int]

    /// The counts of `rows`: what the census reads, and what a test builds to compare with.
    package init(rows: [String: Int]) {
        self.rows = rows
    }

    /// The rows of `table`: zero for a table the store does not have.
    package subscript(table: String) -> Int {
        rows[table] ?? 0
    }

    /// Every table whose count moved since `earlier`, by name; a table only one side has counts as zero on the other.
    package func difference(from earlier: StoreRowCounts) -> StoreRowDifference {
        let tables = Set(rows.keys).union(earlier.rows.keys).sorted()
        return StoreRowDifference(
            moves: tables.compactMap { table in
                earlier[table] == self[table] ? nil : TableRowMove(table: table, before: earlier[table], after: self[table])
            })
    }
}

/// The tables whose row counts moved between two readings (backbone 6.4).
package struct StoreRowDifference: Sendable, Equatable, CustomStringConvertible {
    /// Each table that moved, by name.
    package let moves: [TableRowMove]

    /// No table moved.
    package var isEmpty: Bool { moves.isEmpty }

    /// The moves left once the allowed append-only tables are taken out: a table is taken out only when it moved by
    /// exactly its allowed delta, so an allowed table that grew more (or shrank) is still reported.
    package func excluding(_ allowed: [String: Int]) -> [TableRowMove] {
        moves.filter { move in allowed[move.table] != move.after &- move.before }
    }

    /// One `table before -> after` per move, for a failing expectation's message.
    package var description: String {
        moves.isEmpty ? "no change" : moves.map(\.description).joined(separator: "; ")
    }
}

/// One table whose row count moved (backbone 6.4).
package struct TableRowMove: Sendable, Equatable, CustomStringConvertible {
    /// The table.
    package let table: String
    /// Its rows in the earlier reading.
    package let before: Int
    /// Its rows in the later reading.
    package let after: Int

    /// A move of `table` from `before` to `after` rows.
    package init(table: String, before: Int, after: Int) {
        self.table = table
        self.before = before
        self.after = after
    }

    /// Reads as `event 12 -> 14`.
    package var description: String { "\(table) \(before) -> \(after)" }
}
