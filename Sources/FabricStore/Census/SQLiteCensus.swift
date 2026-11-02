package import FabricCore
package import FabricSQLite

/// The census's side of FabricSQLite's counting hook: FabricSQLite sits below FabricCore, so FabricStore, which opens
/// every store connection, makes the census counters into the counts a connection reports to.
extension ResourceCensus {
    /// The census's counting for SQLite connections (backbone 6.4, CR-W13-70): open connections in `sqlite.connections`,
    /// statements prepared and not yet finalised in `sqlite.statements`. Every connection FabricStore opens through a
    /// composition counts here, so a statement or connection left behind per operation shows as an exact delta.
    package var sqliteCounting: SQLiteCounting {
        .counted(
            connections: CensusSQLiteCount(counter: counter(CensusName("sqlite.connections"))),
            statements: CensusSQLiteCount(counter: counter(CensusName("sqlite.statements"))))
    }
}

/// A census counter as the count a connection reports to: FabricSQLite sits below FabricCore and names only its own
/// protocol.
private struct CensusSQLiteCount: SQLiteLiveCount {
    /// The census counter.
    let counter: LiveCounter

    /// One more connection or statement.
    func opened() {
        counter.opened()
    }

    /// One connection or statement fewer.
    func closed() {
        counter.closed()
    }
}
