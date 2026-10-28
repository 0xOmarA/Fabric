/// A snapshot of the work a `SQLiteConnection` has done since it opened (ES 1.13, docs/TESTING.md "Counters").
///
/// Every field is a deterministic count: the same statements over the same data give the same reading on every
/// run and every machine, unlike a duration. Tests take a reading before and after an operation and assert on the
/// difference (`after - before`), so performance is checked by counted work instead of by a clock. Production
/// reads no field to decide anything.
package struct WorkReading: Sendable, Hashable, CustomStringConvertible {
    /// Runs of prepared statements: the first step after a prepare or a reset. A step after `done` or a failure
    /// starts no run (this build of SQLite answers `misuse` until the statement is reset), so it adds none.
    package let executedStatements: Int64
    /// Statements compiled with `sqlite3_prepare_v3`; a statement served from the connection's cache adds none.
    package let preparedStatements: Int64
    /// SQLite virtual-machine steps (`SQLITE_STMTSTATUS_VM_STEP`): the rows visited, including discarded ones.
    package let virtualMachineSteps: Int64
    /// Steps forward of full table scans (`SQLITE_STMTSTATUS_FULLSCAN_STEP`); an index seek adds none.
    package let fullScanSteps: Int64
    /// Sort operations the plans needed (`SQLITE_STMTSTATUS_SORT`); an order an index provides adds none.
    package let sorts: Int64
    /// Steps forward of the loops that filled automatic indexes, the transient indexes SQLite builds for a join it
    /// has no index for (`SQLITE_STMTSTATUS_AUTOINDEX`): about one per row indexed, so a missing index shows up as
    /// steps that grow with the joined table.
    package let autoIndexSteps: Int64
    /// Commits that appended frames to the write-ahead log, counted by the WAL hook from
    /// `SQLiteConnection.observeWALCommits` on (a connection without that hook counts none).
    package let commits: Int64
    /// Pages the connection asked its pager for, from cache or from disk (`SQLITE_DBSTATUS_CACHE_HIT` plus
    /// `CACHE_MISS`). Only the sum is kept: how it splits into hits and misses depends on what the cache held.
    package let pageRequests: Int64

    /// A reading of the given counts.
    package init(
        executedStatements: Int64, preparedStatements: Int64, virtualMachineSteps: Int64, fullScanSteps: Int64,
        sorts: Int64, autoIndexSteps: Int64, commits: Int64, pageRequests: Int64
    ) {
        self.executedStatements = executedStatements
        self.preparedStatements = preparedStatements
        self.virtualMachineSteps = virtualMachineSteps
        self.fullScanSteps = fullScanSteps
        self.sorts = sorts
        self.autoIndexSteps = autoIndexSteps
        self.commits = commits
        self.pageRequests = pageRequests
    }

    /// No work: the reading of a connection that has run nothing, and the difference of two equal readings.
    package static let zero = WorkReading(
        executedStatements: 0, preparedStatements: 0, virtualMachineSteps: 0, fullScanSteps: 0, sorts: 0,
        autoIndexSteps: 0, commits: 0, pageRequests: 0)

    /// The work done between two readings of one connection, field by field. Wrapping arithmetic, because the
    /// counters only grow and a difference of two readings of the same connection never overflows.
    package static func - (after: WorkReading, before: WorkReading) -> WorkReading {
        WorkReading(
            executedStatements: after.executedStatements &- before.executedStatements,
            preparedStatements: after.preparedStatements &- before.preparedStatements,
            virtualMachineSteps: after.virtualMachineSteps &- before.virtualMachineSteps,
            fullScanSteps: after.fullScanSteps &- before.fullScanSteps,
            sorts: after.sorts &- before.sorts,
            autoIndexSteps: after.autoIndexSteps &- before.autoIndexSteps,
            commits: after.commits &- before.commits,
            pageRequests: after.pageRequests &- before.pageRequests)
    }

    /// Every field by name, so a failed expectation shows which count moved.
    package var description: String {
        "executed \(executedStatements), prepared \(preparedStatements), steps \(virtualMachineSteps), "
            + "full-scan steps \(fullScanSteps), sorts \(sorts), auto-index steps \(autoIndexSteps), commits \(commits), "
            + "page requests \(pageRequests)"
    }
}

/// The running counts of one connection, shared with the statements prepared on it so each statement adds its
/// own work as it runs (no caller has to remember to count).
///
/// Not `Sendable`: the connection and its statements run on one serial executor (backbone 6.1), and the WAL hook
/// that adds commits runs on the committing thread inside `sqlite3_step`, so the counts are never touched from
/// two threads at once.
final class SQLiteWorkLedger {
    /// See `WorkReading.executedStatements`.
    var executedStatements: Int64 = 0
    /// See `WorkReading.preparedStatements`.
    var preparedStatements: Int64 = 0
    /// See `WorkReading.virtualMachineSteps`.
    var virtualMachineSteps: Int64 = 0
    /// See `WorkReading.fullScanSteps`.
    var fullScanSteps: Int64 = 0
    /// See `WorkReading.sorts`.
    var sorts: Int64 = 0
    /// See `WorkReading.autoIndexSteps`.
    var autoIndexSteps: Int64 = 0
    /// See `WorkReading.commits`.
    var commits: Int64 = 0

    /// An empty ledger.
    init() {}

    /// The counts, with the pager's page requests the connection read at the same moment.
    func reading(pageRequests: Int64) -> WorkReading {
        WorkReading(
            executedStatements: executedStatements, preparedStatements: preparedStatements,
            virtualMachineSteps: virtualMachineSteps, fullScanSteps: fullScanSteps, sorts: sorts,
            autoIndexSteps: autoIndexSteps, commits: commits, pageRequests: pageRequests)
    }
}
