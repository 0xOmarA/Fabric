import FabricSQLite
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// A connection's census counting (backbone 6.4, CR-W13-70): an open connection counts until `close()` or its deinit,
/// and every statement, cached, uncached or run by a script, counts from its prepare until its finalisation, so both
/// counts return to zero once the connection and its statements are gone; every run of a statement reaches the run log
/// by its SQL, with the steps it took (CR-W13-145).
@Suite(.scratchDirectory)
struct ConnectionCountingTests {
    /// A fresh database file in its own folder of the test's scratch scope.
    private static func databasePath() throws -> String {
        try TestScratch.newFolder(named: "counting").appending(path: "probe.sqlite").path(percentEncoded: false)
    }

    /// Opens a counted connection, prepares one cached and one uncached statement and runs a two-statement script,
    /// reading both counts while everything is alive; returns those readings after the connection and the uncached
    /// statement are gone.
    private static func useConnection(connections: CountingProbe, statements: CountingProbe) throws -> AliveCounts {
        let connection = try SQLiteConnection(
            path: databasePath(), mode: .createIfMissing, fileSystem: .processDefault,
            counting: .counted(connections: connections, statements: statements))
        try connection.execute("CREATE TABLE probe (value INTEGER); INSERT INTO probe VALUES (1)")
        let cached = try connection.prepared("SELECT value FROM probe")
        _ = try cached.step()
        let uncached = try connection.prepareUncached("SELECT count(*) FROM probe")
        _ = try uncached.step()
        return AliveCounts(connections: connections.count, statements: statements.count)
    }

    /// While open, the connection counts one and its two live statements two (the script's are finalised as they ran);
    /// once it and its statements are gone, both counts are zero and nothing was closed twice.
    @Test func aConnectionAndItsStatementsCountUntilTheyAreGone() throws {
        // Arrange
        let connections = CountingProbe()
        let statements = CountingProbe()

        // Act
        let alive = try Self.useConnection(connections: connections, statements: statements)

        // Assert
        #expect(alive == AliveCounts(connections: 1, statements: 2))
        #expect(connections.count == 0)
        #expect(statements.count == 0)
        #expect(connections.closes == 1)
        #expect(statements.closes == 4)
    }

    /// An explicit `close()` ends the connection's count at once, and a second `close()` closes nothing more.
    @Test func closingTwiceCountsOneClose() throws {
        // Arrange
        let connections = CountingProbe()
        let statements = CountingProbe()
        let connection = try SQLiteConnection(
            path: Self.databasePath(), mode: .createIfMissing, fileSystem: .processDefault,
            counting: .counted(connections: connections, statements: statements))
        _ = try connection.prepared("SELECT 1").step()

        // Act
        connection.close()
        connection.close()

        // Assert
        #expect(connections.count == 0)
        #expect(connections.closes == 1)
        #expect(statements.count == 0)
    }

    /// Two script statements, a cached statement run twice and an uncached one each reach the run log by their SQL, once
    /// per run, and the steps the log was told add up to the connection's virtual-machine steps.
    @Test func everyRunReachesTheRunLogByItsSQLWithItsSteps() throws {
        // Arrange
        let runs = RecordedRuns()
        let connection = try SQLiteConnection(
            path: Self.databasePath(), mode: .createIfMissing, fileSystem: .processDefault,
            counting: .counted(connections: CountingProbe(), statements: CountingProbe(), runs: .logged(runs)))

        // Act
        try connection.execute("CREATE TABLE probe (value INTEGER); INSERT INTO probe VALUES (1)")
        for _ in 0..<2 {
            let cached = try connection.prepared("SELECT value FROM probe")
            while try cached.step() == .row {}
        }
        let uncached = try connection.prepareUncached("SELECT count(*) FROM probe")
        while try uncached.step() == .row {}
        let steps = connection.work.virtualMachineSteps
        connection.close()

        // Assert
        #expect(
            runs.started == [
                "CREATE TABLE probe (value INTEGER);": 1, " INSERT INTO probe VALUES (1)": 1, "SELECT value FROM probe": 2,
                "SELECT count(*) FROM probe": 1,
            ])
        #expect(runs.steps == steps)
        #expect(steps > 0)
    }
}

/// A connection's statement cache reports (CR-W13-133).
@Suite(.scratchDirectory)
struct StatementCacheCountingTests {
    /// A connection whose cache reports to a probe prepares one text twice and another once, and an uncached
    /// statement: the cache reports each of the two texts once, when it first caches it, the uncached statement never,
    /// and its close releases both texts, each once.
    @Test func aCacheReportsEachTextItCachesOnceAndReleasesItAtClose() throws {
        // Arrange
        let cache = CacheProbe()
        let connection = try SQLiteConnection(
            path: try TestScratch.newFolder(named: "cache").appending(path: "probe.sqlite").path(percentEncoded: false), mode: .createIfMissing,
            fileSystem: .processDefault, counting: .counted(connections: CountingProbe(), statements: CountingProbe(), cache: .counted(cache)))
        _ = try connection.prepared("SELECT 1").step()
        _ = try connection.prepared("SELECT 1").step()
        _ = try connection.prepared("SELECT 2").step()
        _ = try connection.prepareUncached("SELECT 3").step()
        let open = cache.events

        // Act
        connection.close()

        // Assert
        #expect(open == ["cached SELECT 1", "cached SELECT 2"])
        #expect(cache.events.dropFirst(2).sorted() == ["released SELECT 1", "released SELECT 2"])
    }
}

/// A statement cache's reports in order, standing in for FabricStore's census of cached texts.
private final class CacheProbe: SQLiteStatementCacheCount {
    /// The reports so far.
    private let log = Mutex([String]())

    /// The reports so far, as `cached <sql>` and `released <sql>`.
    var events: [String] { log.withLock { $0 } }

    /// Records a cached text.
    func cached(_ sql: String) {
        log.withLock { $0.append("cached \(sql)") }
    }

    /// Records a released text.
    func released(_ sql: String) {
        log.withLock { $0.append("released \(sql)") }
    }
}

/// The counts read while a connection was alive.
private struct AliveCounts: Equatable {
    /// Open connections.
    let connections: Int
    /// Live statements.
    let statements: Int
}

/// A live count that records opens and closes, standing in for a census counter (FabricSQLite cannot import FabricCore).
private final class CountingProbe: SQLiteLiveCount {
    /// Opens and closes so far.
    private let state = Mutex(ProbeState())

    /// Opens minus closes.
    var count: Int { state.withLock { $0.opens - $0.closes } }

    /// Closes so far.
    var closes: Int { state.withLock { $0.closes } }

    /// One more object.
    func opened() {
        state.withLock { $0.opens += 1 }
    }

    /// One object fewer.
    func closed() {
        state.withLock { $0.closes += 1 }
    }
}

/// The opens and closes of a probe.
private struct ProbeState {
    /// Opens.
    var opens = 0
    /// Closes.
    var closes = 0
}

/// A run log that records the runs begun per SQL text and the steps of every run that ended, standing in for a census
/// tally (FabricSQLite cannot import FabricCore).
private final class RecordedRuns: SQLiteRunLog {
    /// The runs and steps so far.
    private let state = Mutex(RunsState())

    /// Runs begun, by SQL text.
    var started: [String: Int] { state.withLock { $0.started } }

    /// Steps of the runs that ended.
    var steps: Int64 { state.withLock { $0.steps } }

    /// One run began.
    func started(_ sql: () -> String) {
        let text = sql()
        state.withLock { $0.started[text, default: 0] += 1 }
    }

    /// One run ended.
    func ended(steps: Int64, _ sql: () -> String) {
        state.withLock { $0.steps += steps }
    }
}

/// The runs and steps of a run log.
private struct RunsState {
    /// Runs begun, by SQL text.
    var started: [String: Int] = [:]
    /// Steps of the runs that ended.
    var steps: Int64 = 0
}
