internal import FabricCore
internal import FabricSQLite
internal import Synchronization

/// The census's side of FabricSQLite's counting hook: FabricSQLite sits below FabricCore, so FabricStore, which opens
/// every store connection, makes the census counters into the counts a connection reports to.
extension ResourceCensus {
    /// The census's counting for SQLite connections (backbone 6.4, CR-W13-70, CR-W13-133, CR-W13-145): open
    /// connections in `sqlite.connections`, statements prepared and not yet finalised in `sqlite.statements`, what the
    /// connections' statement caches hold in `texts` (`sqlite.statements.cached`, `sqlite.statementTexts`), and the
    /// runs of every statement by its SQL in the `sqlite.runs` tally while a test records it. Every connection
    /// FabricStore opens through a composition counts here, so a statement or connection left behind per operation
    /// shows as an exact delta and the statements a path runs show by name.
    func sqliteCounting(texts: CensusStatementTexts) -> SQLiteCounting {
        .counted(
            connections: CensusSQLiteCount(counter: counter(CensusName("sqlite.connections"))),
            statements: CensusSQLiteCount(counter: counter(CensusName("sqlite.statements"))), cache: .counted(texts),
            runs: .logged(CensusSQLiteRuns(tally: tally(CensusName("sqlite.runs")))))
    }
}

/// The statements the caches of one opener's connections hold (backbone 6.4, CR-W13-133): every cached statement in
/// `sqlite.statements.cached`, and each SQL text cached by at least one of the connections once in
/// `sqlite.statementTexts`. A `ReaderPool` hands each read to its next reader in turn, so which reader first prepares a
/// text depends on how the reads of one instant interleave, and the cached statements of a pool of four readers can
/// grow by one in any later minute as a reader meets a text another reader cached before; the texts the pool caches
/// between them do not depend on that. A growth check of a composition compares the texts and the statements outside
/// every cache (`sqlite.statements` less `sqlite.statements.cached`) for equality, and neither can grow without a
/// statement kind or a statement left behind: a cache holds at most one statement per connection and text.
final class CensusStatementTexts: SQLiteStatementCacheCount {
    /// The connections that cache a statement for each text.
    private let holders = Mutex([String: Int]())
    /// `sqlite.statements.cached`.
    private let statements: LiveCounter
    /// `sqlite.statementTexts`.
    private let texts: LiveCounter

    /// The texts of an opener's connections, counted in `census`.
    init(census: ResourceCensus) {
        statements = census.counter(CensusName("sqlite.statements.cached"))
        texts = census.counter(CensusName("sqlite.statementTexts"))
    }

    /// One connection more caches a statement for `sql`: a new cached statement, and a new text when no connection of
    /// the opener held it.
    func cached(_ sql: String) {
        statements.opened()
        let first = holders.withLock { holders in
            holders[sql, default: 0] &+= 1
            return holders[sql] == 1
        }
        if first {
            texts.opened()
        }
    }

    /// One connection fewer caches a statement for `sql`: the text goes when it was the last.
    func released(_ sql: String) {
        statements.closed()
        let last = holders.withLock { holders in
            guard let count = holders[sql] else {
                return false
            }
            if count > 1 {
                holders[sql] = count &- 1
                return false
            }
            holders[sql] = nil
            return true
        }
        if last {
            texts.closed()
        }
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
