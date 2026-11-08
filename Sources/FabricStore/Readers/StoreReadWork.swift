package import Foundation
internal import Synchronization

/// The read work done on one account store in this process, across every reader connection opened on it (agent access
/// 17.3's `accessWork`, CR-W12-109, BB 10.5): the statements its snapshots ran (queries, interning lookups and
/// migration-job reads, all through `ReadTransaction.counted`), the SQLite virtual-machine steps they took
/// (`ReadTransaction.statementSteps`, summed) and the rows they returned, cumulative from the first reader opened. A
/// counted test subtracts two readings to see exactly what a request read from which store (AA-B5 compares the steps
/// and rows across store sizes); nothing decides on it. The snapshot's own version read and transaction control are
/// not counted, so a read of one row by one statement reads as one statement, that statement's steps and one row.
/// Writes are not counted. The tallies live for the process, one per store file it read.
///
/// ```swift
/// let before = StoreReadWork.of(store.paths.store).reading
/// _ = try await pool.read { snapshot in try snapshot.query(OneRowQuery.row, NoBindings()) }
/// let read = StoreReadWork.of(store.paths.store).reading - before   // statements 1, rows 1
/// ```
package final class StoreReadWork: Sendable {
    /// Every store file's tally in this process, by standardized path: a reader opened again on the same file adds to
    /// the same tally.
    private static let tallies = Mutex<[String: StoreReadWork]>([:])

    /// The statements run.
    private let statements = Atomic<Int64>(0)
    /// The virtual-machine steps they took.
    private let steps = Atomic<Int64>(0)
    /// The rows returned.
    private let rows = Atomic<Int64>(0)

    /// A tally at zero; only `of(_:)` makes one.
    private init() {}

    /// The tally of the store file at `file`.
    package static func of(_ file: URL) -> StoreReadWork {
        let key = file.standardizedFileURL.path(percentEncoded: false)
        return tallies.withLock { tallies in
            if let tally = tallies[key] {
                return tally
            }
            let tally = StoreReadWork()
            tallies[key] = tally
            return tally
        }
    }

    /// What was read so far.
    package var reading: StoreReadReading {
        StoreReadReading(statements: statements.load(ordering: .relaxed), statementSteps: steps.load(ordering: .relaxed), rows: rows.load(ordering: .relaxed))
    }

    /// One statement ran, taking `stepCount` virtual-machine steps and returning `count` rows.
    func record(steps stepCount: Int64, rows count: Int) {
        statements.add(1, ordering: .relaxed)
        steps.add(stepCount, ordering: .relaxed)
        rows.add(Int64(count), ordering: .relaxed)
    }
}

/// One reading of a `StoreReadWork`, or the difference of two.
package struct StoreReadReading: Sendable, Hashable {
    /// Statements run.
    package let statements: Int64
    /// The SQLite virtual-machine steps they took.
    package let statementSteps: Int64
    /// Rows returned.
    package let rows: Int64

    /// A reading of its counts.
    package init(statements: Int64, statementSteps: Int64, rows: Int64) {
        self.statements = statements
        self.statementSteps = statementSteps
        self.rows = rows
    }

    /// Nothing read.
    package static let zero = StoreReadReading(statements: 0, statementSteps: 0, rows: 0)

    /// The work between `earlier` and `later`.
    package static func - (later: StoreReadReading, earlier: StoreReadReading) -> StoreReadReading {
        StoreReadReading(
            statements: later.statements &- earlier.statements, statementSteps: later.statementSteps &- earlier.statementSteps,
            rows: later.rows &- earlier.rows)
    }
}
