import Foundation
import Testing

import FabricSQLite
import FabricTestScratch
import FabricTestScratchTesting

/// The work counters of a connection (`SQLiteConnection.work`, docs/TESTING.md rule 4): each counts exactly the
/// work it names, the same work counts the same on every run, and a reading difference isolates one operation.
@Suite(.scratchDirectory)
struct ConnectionWorkTests {
    /// The path of a database file in a fresh folder of the test's scratch scope.
    private static func freshPath() throws -> String {
        try TestScratch.newFolder(named: "work").appending(path: "work.sqlite").path(percentEncoded: false)
    }

    /// A connection on a fresh database file.
    private static func freshConnection() throws -> SQLiteConnection {
        try SQLiteConnection(path: freshPath(), mode: .createIfMissing)
    }

    /// The path of a database file holding `t(id INTEGER PRIMARY KEY, v INTEGER, payload BLOB)` with `rows` rows,
    /// `v = id` and a 200-byte payload each, so the table spans many pages; the connection that wrote it is closed.
    private static func populatedPath(rows: Int) throws -> String {
        let path = try freshPath()
        let connection = try SQLiteConnection(path: path, mode: .createIfMissing)
        try connection.execute(
            """
            CREATE TABLE t (id INTEGER PRIMARY KEY, v INTEGER NOT NULL, payload BLOB NOT NULL);
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < \(rows))
            INSERT INTO t (id, v, payload) SELECT i, i, zeroblob(200) FROM n;
            """)
        connection.close()
        return path
    }

    /// A newly opened connection on a database file holding `rows` rows of `t` (see `populatedPath(rows:)`).
    private static func connection(withRows rows: Int) throws -> SQLiteConnection {
        try SQLiteConnection(path: populatedPath(rows: rows), mode: .existingOnly)
    }

    /// Runs `sql` through the statement cache to its end, binding `values` in order, and returns the work it
    /// counted.
    private static func work(of sql: String, binding values: [SQLiteValue] = [], on connection: SQLiteConnection)
        throws -> WorkReading
    {
        let before = connection.work
        let statement = try connection.prepared(sql)
        for (offset, value) in values.enumerated() {
            try statement.bind(value, at: Int32(offset + 1))
        }
        while try statement.step() == .row {}
        return connection.work - before
    }

    /// A query that must scan the whole table steps forward through every row in its full scan, while a seek by
    /// the integer primary key takes no full-scan step at all: the counter tells a scan from a seek.
    @Test func fullScanStepsCountATableScanAndNoneForAKeySeek() throws {
        // Arrange
        let connection = try Self.connection(withRows: 100)

        // Act
        let scan = try Self.work(of: "SELECT id FROM t WHERE v = ?", binding: [.integer(50)], on: connection)
        let seek = try Self.work(of: "SELECT v FROM t WHERE id = ?", binding: [.integer(50)], on: connection)

        // Assert
        #expect(scan.fullScanSteps == 99)
        #expect(seek.fullScanSteps == 0)
        #expect(seek.virtualMachineSteps < scan.virtualMachineSteps)
    }

    /// The same statement over the same data counts the same work on every run: steps, sorts, page requests and
    /// one execution each time. Only the first run prepares the statement.
    @Test func repeatedQueryCountsTheSameWorkOnEveryRun() throws {
        // Arrange
        let connection = try Self.connection(withRows: 300)
        let sql = "SELECT id FROM t WHERE v > ? ORDER BY v DESC"

        // Act
        let first = try Self.work(of: sql, binding: [.integer(10)], on: connection)
        let second = try Self.work(of: sql, binding: [.integer(10)], on: connection)
        let third = try Self.work(of: sql, binding: [.integer(10)], on: connection)

        // Assert
        #expect(second == third)
        #expect(first.virtualMachineSteps == second.virtualMachineSteps)
        #expect(first.fullScanSteps == second.fullScanSteps)
        #expect(first.sorts == 1)
        #expect(second.sorts == 1)
        #expect(first.executedStatements == 1)
        #expect(second.executedStatements == 1)
        #expect(first.preparedStatements == 1)
        #expect(second.preparedStatements == 0)
        #expect(second.virtualMachineSteps > 0)
        #expect(second.pageRequests > 0)
    }

    /// A statement served from the connection's cache adds no prepare, while every uncached statement adds one.
    @Test func cachedStatementAddsNoPrepare() throws {
        // Arrange
        let connection = try Self.freshConnection()
        let sql = "SELECT 1"
        let start = connection.work

        // Act
        _ = try connection.prepared(sql)
        let afterFirst = connection.work
        _ = try connection.prepared(sql)
        let afterCached = connection.work
        _ = try connection.prepareUncached(sql)
        _ = try connection.prepareUncached(sql)
        let afterUncached = connection.work

        // Assert
        #expect((afterFirst - start).preparedStatements == 1)
        #expect((afterCached - afterFirst).preparedStatements == 0)
        #expect((afterUncached - afterCached).preparedStatements == 2)
    }

    /// A plan that needs a sort counts one, an order the primary key provides counts none; a join on an
    /// unindexed column counts the steps of filling the automatic index SQLite builds over the 100 joined rows
    /// (one step forward per row after the first), and the same join over an index none.
    @Test func sortsAndAutomaticIndexesCountThePlansThatNeedThem() throws {
        // Arrange
        let connection = try Self.connection(withRows: 200)
        try connection.execute(
            """
            CREATE TABLE u (k INTEGER NOT NULL);
            INSERT INTO u (k) SELECT v FROM t WHERE id % 2 = 0;
            CREATE TABLE w (k INTEGER NOT NULL);
            CREATE INDEX w_k ON w (k);
            INSERT INTO w (k) SELECT k FROM u;
            """)

        // Act
        let sorted = try Self.work(of: "SELECT id FROM t ORDER BY v DESC", on: connection)
        let ordered = try Self.work(of: "SELECT id FROM t ORDER BY id", on: connection)
        let automatic = try Self.work(of: "SELECT count(*) FROM t, u WHERE u.k = t.v + 0", on: connection)
        let indexed = try Self.work(of: "SELECT count(*) FROM t, w WHERE w.k = t.v + 0", on: connection)

        // Assert
        #expect(sorted.sorts == 1)
        #expect(ordered.sorts == 0)
        #expect(automatic.autoIndexSteps == 99)
        #expect(indexed.autoIndexSteps == 0)
    }

    /// Each run of a statement counts one execution, however many rows it steps through: a run stepped to its end,
    /// a run abandoned and reset, and a run whose only step fails.
    @Test func eachRunCountsOneExecutedStatement() throws {
        // Arrange
        let connection = try Self.connection(withRows: 3)
        let start = connection.work
        let rows = try connection.prepared("SELECT id FROM t ORDER BY id")
        let insert = try connection.prepared("INSERT INTO t (id, v, payload) VALUES (1, 1, x'')")

        // Act
        while try rows.step() == .row {}
        try rows.reset()
        _ = try rows.step()
        try rows.reset()
        let duplicate = Result { () throws(SQLiteFailure) in try insert.step() }
        let counted = connection.work - start

        // Assert
        #expect(throws: SQLiteFailure.self) { try duplicate.get() }
        #expect(counted.executedStatements == 3)
    }

    /// A step after a finished run starts no new run: SQLite answers `misuse` until the statement is reset (this
    /// build omits the automatic reset), so neither a step after `done` nor one after a failed step counts an
    /// execution.
    @Test func stepAfterAFinishedRunCountsNoExecutedStatement() throws {
        // Arrange
        let connection = try Self.connection(withRows: 3)
        let rows = try connection.prepared("SELECT id FROM t ORDER BY id")
        let insert = try connection.prepared("INSERT INTO t (id, v, payload) VALUES (1, 1, x'')")
        while try rows.step() == .row {}
        let failed = Result { () throws(SQLiteFailure) in try insert.step() }
        let start = connection.work

        // Act
        let afterDone = Result { () throws(SQLiteFailure) in try rows.step() }
        let afterFailure = Result { () throws(SQLiteFailure) in try insert.step() }
        let counted = connection.work - start

        // Assert
        #expect(throws: SQLiteFailure.self) { try failed.get() }
        #expect(afterDone.failureCode == .misuse)
        #expect(afterFailure.failureCode == .misuse)
        #expect(counted.executedStatements == 0)
    }

    /// A run left unfinished still counts its work: once its statement is reset for the next use, and once an
    /// uncached statement is released. Each first row comes after 40 rejected rows, 40 steps forward of the scan.
    @Test func unfinishedRunCountsItsWorkWhenResetOrReleased() throws {
        // Arrange
        let connection = try Self.connection(withRows: 50)
        let sql = "SELECT id FROM t WHERE v > 40"
        let cached = try connection.prepared(sql)
        _ = try cached.step()
        let beforeReset = connection.work

        // Act
        _ = try connection.prepared(sql)
        let afterReset = connection.work
        try Self.stepOnceAndRelease(sql, on: connection)
        let afterRelease = connection.work

        // Assert
        #expect((afterReset - beforeReset).fullScanSteps == 40)
        #expect((afterRelease - afterReset).fullScanSteps == 40)
        #expect((afterRelease - afterReset).executedStatements == 1)
    }

    /// Prepares `sql` outside the cache, takes one row and lets the statement go.
    private static func stepOnceAndRelease(_ sql: String, on connection: SQLiteConnection) throws {
        let statement = try connection.prepareUncached(sql)
        _ = try statement.step()
    }

    /// Once the WAL hook is observed, every commit that appends frames counts one: autocommit writes and an
    /// explicit transaction alike, while a read-only transaction and a rolled-back one count none.
    @Test func commitCountCountsEachCommitTheWALHookObserves() throws {
        // Arrange
        let connection = try Self.connection(withRows: 1)
        try connection.execute("PRAGMA journal_mode = WAL")
        try connection.observeWALCommits { _, _ in }
        let start = connection.work

        // Act
        try connection.execute("INSERT INTO t (v, payload) VALUES (2, x'')")
        try connection.execute("INSERT INTO t (v, payload) VALUES (3, x'')")
        try connection.execute(
            "BEGIN; INSERT INTO t (v, payload) VALUES (4, x''); INSERT INTO t (v, payload) VALUES (5, x''); COMMIT")
        try connection.execute("BEGIN; SELECT count(*) FROM t; COMMIT")
        try connection.execute("BEGIN; INSERT INTO t (v, payload) VALUES (6, x''); ROLLBACK")
        let counted = connection.work - start

        // Assert
        #expect(counted.commits == 3)
        #expect(connection.commitCount == 3)
    }

    /// The statements of the script the two executed-script tests run, in order: a table created, filled from a
    /// full scan of `t` and read back in an order that needs a sort.
    private static let scriptStatements = [
        "CREATE TABLE s (k INTEGER NOT NULL)",
        "INSERT INTO s (k) SELECT v FROM t",
        "SELECT k FROM s ORDER BY k DESC",
    ]

    /// A script `execute` runs counts exactly the work its statements count when each is prepared and run on its
    /// own over the same data: one prepare and one execution per statement, and every step, scan step, sort and
    /// page request. Comments between and after the statements compile to nothing and count nothing.
    @Test func executedScriptCountsTheWorkOfEachOfItsStatements() throws {
        // Arrange
        let scripted = try Self.connection(withRows: 100)
        let oneByOne = try Self.connection(withRows: 100)
        let script =
            Self.scriptStatements.joined(separator: "; -- the next statement follows\n") + "; -- the script ends\n"

        // Act
        let start = scripted.work
        try scripted.execute(script)
        let scriptWork = scripted.work - start
        let separateStart = oneByOne.work
        for sql in Self.scriptStatements {
            let statement = try oneByOne.prepareUncached(sql)
            while try statement.step() == .row {}
        }
        let separateWork = oneByOne.work - separateStart

        // Assert
        #expect(scriptWork == separateWork)
        #expect(scriptWork.preparedStatements == 3)
        #expect(scriptWork.executedStatements == 3)
        #expect(scriptWork.sorts == 1)
        #expect(scriptWork.fullScanSteps > 0)
    }

    /// A script stops at its first failing statement: the statements before it count their work, the failing one
    /// counts its execution, and the statements after it are neither prepared nor run.
    @Test func executedScriptStopsCountingAtItsFailingStatement() throws {
        // Arrange
        let connection = try Self.connection(withRows: 3)
        let start = connection.work

        // Act
        let outcome = Result { () throws(SQLiteFailure) in
            try connection.execute(
                """
                INSERT INTO t (id, v, payload) VALUES (4, 4, x'');
                INSERT INTO t (id, v, payload) VALUES (1, 1, x'');
                INSERT INTO t (id, v, payload) VALUES (5, 5, x'');
                """)
        }
        let counted = connection.work - start
        let stored = try Self.count(of: "SELECT count(*) FROM t", on: connection)

        // Assert
        #expect(outcome.failureCode == .constraint)
        #expect(counted.preparedStatements == 2)
        #expect(counted.executedStatements == 2)
        #expect(counted.virtualMachineSteps > 0)
        #expect(stored == 4)
    }

    /// The integer the first column of the first row of `sql` holds.
    private static func count(of sql: String, on connection: SQLiteConnection) throws -> Int64 {
        let statement = try connection.prepareUncached(sql)
        _ = try statement.step()
        guard case .integer(let value) = statement.column(at: 0) else {
            Issue.record("\(sql) returned no integer")
            return -1
        }
        return value
    }

    /// The pager is asked for the same pages whether they come from disk or from its cache: a scan on a newly
    /// opened connection counts exactly what the same scan counts again once the pages are cached, at least every
    /// page of the table, while a key seek counts only the pages on its path from the root. The count survives the
    /// connection's close.
    @Test func pageRequestsCountTheSamePagesFromAColdOrAWarmCache() throws {
        // Arrange
        let connection = try Self.connection(withRows: 400)
        let scanSQL = "SELECT count(*) FROM t WHERE v > ?"
        let tablePages = try Self.pageCount(of: connection)
        _ = try connection.prepared(scanSQL)

        // Act
        let cold = try Self.work(of: scanSQL, binding: [.integer(0)], on: connection)
        let warm = try Self.work(of: scanSQL, binding: [.integer(0)], on: connection)
        let seek = try Self.work(of: "SELECT v FROM t WHERE id = ?", binding: [.integer(200)], on: connection)
        let open = connection.work
        connection.close()
        let closed = connection.work

        // Assert
        #expect(cold.pageRequests == warm.pageRequests)
        #expect(cold.pageRequests >= tablePages - 2)
        #expect(seek.pageRequests > 0)
        #expect(seek.pageRequests <= 4)
        #expect(closed == open)
    }

    /// The pages of the database file.
    private static func pageCount(of connection: SQLiteConnection) throws -> Int64 {
        let statement = try connection.prepareUncached("PRAGMA page_count")
        _ = try statement.step()
        guard case .integer(let pages) = statement.column(at: 0) else {
            Issue.record("page_count is not an integer")
            return 0
        }
        return pages
    }

    /// The difference of two readings subtracts every counter from its own counterpart.
    @Test func readingDifferenceSubtractsEachCounterFromItsOwn() {
        // Arrange
        let before = WorkReading(
            executedStatements: 1, preparedStatements: 2, virtualMachineSteps: 3, fullScanSteps: 4, sorts: 5,
            autoIndexSteps: 6, commits: 7, pageRequests: 8)
        let after = WorkReading(
            executedStatements: 11, preparedStatements: 22, virtualMachineSteps: 33, fullScanSteps: 44, sorts: 55,
            autoIndexSteps: 66, commits: 77, pageRequests: 88)

        // Act
        let difference = after - before

        // Assert
        #expect(
            difference
                == WorkReading(
                    executedStatements: 10, preparedStatements: 20, virtualMachineSteps: 30, fullScanSteps: 40,
                    sorts: 50, autoIndexSteps: 60, commits: 70, pageRequests: 80))
        #expect(before - before == .zero)
    }
}

extension Result where Failure == SQLiteFailure {
    /// The SQLite result code of a failed step, or `nil` for a step that succeeded, so a test can name the code it
    /// expects without unwrapping the failure.
    fileprivate var failureCode: SQLiteResultCode? {
        guard case .failure(let failure) = self else { return nil }
        return failure.code
    }
}
