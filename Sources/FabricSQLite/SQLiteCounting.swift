/// One live count a connection reports to (backbone 6.4, CR-W13-70): FabricCore's `LiveCounter`, which FabricSQLite
/// cannot import (it sits below FabricCore), so FabricStore hands its census counters in through this protocol.
package protocol SQLiteLiveCount: Sendable {
    /// One more object is live.
    func opened()
    /// One object fewer is live.
    func closed()
}

/// Where a connection counts itself and its statements (backbone 6.4): a leak of one statement or one connection per
/// operation shows as an exact delta in the composition's census instead of hiding in a footprint reading.
///
/// ```swift
/// let connection = try SQLiteConnection(
///     path: url.path, mode: .existingOnly, fileSystem: .processDefault,
///     counting: .counted(connections: census.connections, statements: census.statements))
/// ```
package enum SQLiteCounting: Sendable {
    /// Nowhere: a connection outside every census (FabricSQLite's own tests, tools).
    case uncounted
    /// Open connections in `connections` (from a successful open to `close()` or deinit), and statements prepared and
    /// not yet finalised, cached or not, in `statements`.
    case counted(connections: any SQLiteLiveCount, statements: any SQLiteLiveCount)

    /// A connection opened.
    func connectionOpened() {
        if case .counted(let connections, _) = self {
            connections.opened()
        }
    }

    /// A connection closed.
    func connectionClosed() {
        if case .counted(let connections, _) = self {
            connections.closed()
        }
    }

    /// A statement was prepared.
    func statementPrepared() {
        if case .counted(_, let statements) = self {
            statements.opened()
        }
    }

    /// A statement was finalised.
    func statementFinalized() {
        if case .counted(_, let statements) = self {
            statements.closed()
        }
    }
}
