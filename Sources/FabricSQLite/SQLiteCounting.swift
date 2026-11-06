/// One live count a connection reports to (backbone 6.4, CR-W13-70): FabricCore's `LiveCounter`, which FabricSQLite
/// cannot import (it sits below FabricCore), so FabricStore hands its census counters in through this protocol.
package protocol SQLiteLiveCount: Sendable {
    /// One more object is live.
    func opened()
    /// One object fewer is live.
    func closed()
}

/// Where a composition's statement runs are recorded by their SQL text while a test asks for it (backbone 6.4,
/// CR-W13-145): FabricCore's `RunTally`, handed in by FabricStore as the live counts are. A statement reports the first
/// step of each run and its virtual-machine steps when the run ends; the SQL text is built only while the log records.
package protocol SQLiteRunLog: Sendable {
    /// A run of the statement whose SQL `sql` gives began.
    func started(_ sql: () -> String)
    /// A run of the statement whose SQL `sql` gives ended after `steps` virtual-machine steps.
    func ended(steps: Int64, _ sql: () -> String)
}

/// Where a connection counts itself and its statements (backbone 6.4): a leak of one statement or one connection per
/// operation shows as an exact delta in the composition's census instead of hiding in a footprint reading, and the
/// statements a path runs show by name in its run log (CR-W13-145).
///
/// ```swift
/// let connection = try SQLiteConnection(
///     path: url.path, mode: .existingOnly, fileSystem: .processDefault,
///     counting: .counted(connections: census.connections, statements: census.statements, runs: census.runs))
/// ```
package enum SQLiteCounting: Sendable {
    /// Nowhere: a connection outside every census (FabricSQLite's own tests, tools).
    case uncounted
    /// Open connections in `connections` (from a successful open to `close()` or deinit), statements prepared and not
    /// yet finalised, cached or not, in `statements`, and every statement run in `runs`.
    case counted(connections: any SQLiteLiveCount, statements: any SQLiteLiveCount, runs: any SQLiteRunLog)

    /// A connection opened.
    func connectionOpened() {
        if case .counted(let connections, _, _) = self {
            connections.opened()
        }
    }

    /// A connection closed.
    func connectionClosed() {
        if case .counted(let connections, _, _) = self {
            connections.closed()
        }
    }

    /// A statement was prepared.
    func statementPrepared() {
        if case .counted(_, let statements, _) = self {
            statements.opened()
        }
    }

    /// A statement was finalised.
    func statementFinalized() {
        if case .counted(_, let statements, _) = self {
            statements.closed()
        }
    }

    /// A run of the statement whose SQL `sql` gives began.
    func runStarted(_ sql: () -> String) {
        if case .counted(_, _, let runs) = self {
            runs.started(sql)
        }
    }

    /// A run of the statement whose SQL `sql` gives ended after `steps` virtual-machine steps.
    func runEnded(steps: Int64, _ sql: () -> String) {
        if case .counted(_, _, let runs) = self {
            runs.ended(steps: steps, sql)
        }
    }
}
