package import FabricCore
package import FabricSQLite

/// The census's side of FabricSQLite's counting hook: FabricSQLite sits below FabricCore, so FabricStore, which opens
/// every store connection, makes the census counters into the counts a connection reports to.
extension ResourceCensus {
    /// The census's counting for SQLite connections (backbone 6.4, CR-W13-70): open connections in `sqlite.connections`,
    /// statements prepared and not yet finalised in `sqlite.statements`, and the runs of every statement by its SQL in
    /// the `sqlite.runs` tally while a test records it (CR-W13-145). Every connection FabricStore opens through a
    /// composition counts here, so a statement or connection left behind per operation shows as an exact delta and the
    /// statements a path runs show by name.
    package var sqliteCounting: SQLiteCounting {
        .counted(
            connections: CensusSQLiteCount(counter: counter(CensusName("sqlite.connections"))),
            statements: CensusSQLiteCount(counter: counter(CensusName("sqlite.statements"))),
            runs: CensusSQLiteRuns(tally: tally(CensusName("sqlite.runs"))))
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

/// A census tally as the run log a connection reports to: FabricSQLite sits below FabricCore and names only its own
/// protocol.
private struct CensusSQLiteRuns: SQLiteRunLog {
    /// The census tally.
    let tally: RunTally

    /// One run of the statement began.
    func started(_ sql: () -> String) {
        tally.started(sql)
    }

    /// One run of the statement ended after `steps` steps.
    func ended(steps: Int64, _ sql: () -> String) {
        tally.ended(steps: steps, sql)
    }
}
