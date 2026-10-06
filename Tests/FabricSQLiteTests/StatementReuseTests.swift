import Foundation
import Testing

import FabricSQLite
import FabricTestScratch
import FabricTestScratchTesting

/// Reuse of a cached statement after one of its steps failed (DC 2.2).
@Suite(.scratchDirectory)
struct StatementReuseTests {
    /// A cached insert whose step failed with a constraint error runs cleanly on its next use: the failure is
    /// thrown once, by the failing step, and never replayed by the reset that precedes the next use.
    @Test func cachedStatementAfterAFailedStepRunsCleanlyOnReuse() throws {
        // Arrange
        let path = try TestScratch.newFolder(named: "sqlite").appending(path: "reuse.sqlite").path(percentEncoded: false)
        let connection = try SQLiteConnection(path: path, mode: .createIfMissing)
        try connection.execute("CREATE TABLE t (v INTEGER PRIMARY KEY)")
        let insert = "INSERT INTO t (v) VALUES (?)"
        let first = try connection.prepared(insert)
        try first.bind(.integer(1), at: 1)
        _ = try first.step()
        let duplicate = try connection.prepared(insert)
        try duplicate.bind(.integer(1), at: 1)
        let failure = #expect(throws: SQLiteFailure.self) { _ = try duplicate.step() }

        // Act
        let reused = try connection.prepared(insert)
        try reused.bind(.integer(2), at: 1)
        let step = try reused.step()
        let count = try connection.prepared("SELECT count(*) FROM t")
        _ = try count.step()

        // Assert
        #expect(failure?.code == .constraint)
        #expect(step == .done)
        #expect(count.column(at: 0) == .integer(2))
    }
}
