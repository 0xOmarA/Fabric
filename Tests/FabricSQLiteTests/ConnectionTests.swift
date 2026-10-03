import Foundation
import Testing

import FabricSQLite

/// The SQLite boundary: connection switches, typed binding and result-code classification (DC 2.1 to 2.3).
struct ConnectionTests {
    /// A fresh database file in its own temporary folder.
    private static func temporaryDatabasePath() throws -> String {
        let folder = FileManager.default.temporaryDirectory.appending(path: "fabric-sqlite-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "probe.sqlite").path(percentEncoded: false)
    }

    /// With `SQLITE_DBCONFIG_DQS_DML` off (DC 2.1), a double-quoted word that names no column is an error instead of
    /// silently becoming a string literal, so a mistyped column name can never read as text; the switch also reports
    /// the state it was set to.
    @Test func doubleQuotedLiteralIsRejectedOnceTheSwitchIsOff() throws {
        // Arrange
        let connection = try SQLiteConnection(path: Self.temporaryDatabasePath(), mode: .createIfMissing)
        let reported = try connection.configure(.doubleQuotedStringsInDML, .off)

        // Act
        let failure = #expect(throws: SQLiteFailure.self) {
            _ = try connection.prepareUncached("SELECT \"no_such_column\"")
        }

        // Assert
        #expect(reported == .off)
        #expect(failure?.code == .error)
        #expect(failure?.message.contains("no_such_column") == true)
    }

    /// The control for the refusal above: with the switch on, SQLite's legacy behaviour reads the same double-quoted
    /// word as text, which shows the refusal comes from the switch and not from the statement.
    @Test func doubleQuotedLiteralIsReadAsTextWhileTheSwitchIsOn() throws {
        // Arrange
        let connection = try SQLiteConnection(path: Self.temporaryDatabasePath(), mode: .createIfMissing)
        _ = try connection.configure(.doubleQuotedStringsInDML, .on)
        let statement = try connection.prepareUncached("SELECT \"legacy\"")

        // Act
        let step = try statement.step()

        // Assert
        #expect(step == .row)
        #expect(statement.column(at: 0) == .text("legacy"))
    }

    /// `state(of:)` reads back what `configure` set for `defensive`, `trusted_schema` and `no_ckpt_on_close`, the
    /// values the store's connection probes compare (DC 2.1).
    @Test func switchesReportTheStateThatWasSet() throws {
        // Arrange
        let connection = try SQLiteConnection(path: Self.temporaryDatabasePath(), mode: .createIfMissing)

        // Act
        _ = try connection.configure(.defensive, .on)
        _ = try connection.configure(.trustedSchema, .off)
        _ = try connection.configure(.noCheckpointOnClose, .on)

        // Assert
        #expect(try connection.state(of: .defensive) == .on)
        #expect(try connection.state(of: .trustedSchema) == .off)
        #expect(try connection.state(of: .noCheckpointOnClose) == .on)
    }

    /// Defensive mode keeps `sqlite_schema` read-only even after `PRAGMA writable_schema = 1`, so no statement can
    /// damage the schema directly (DC 2.1).
    @Test func defensiveModeRefusesWritableSchemaEdits() throws {
        // Arrange
        let connection = try SQLiteConnection(path: Self.temporaryDatabasePath(), mode: .createIfMissing)
        _ = try connection.configure(.defensive, .on)
        try connection.execute("CREATE TABLE t (x INTEGER) STRICT")
        try connection.execute("PRAGMA writable_schema = 1")

        // Act
        let failure = #expect(throws: SQLiteFailure.self) {
            try connection.execute("UPDATE sqlite_schema SET sql = 'CREATE TABLE t (y)' WHERE name = 't'")
        }

        // Assert
        #expect(failure?.code == .error)
        #expect(failure?.message.contains("sqlite_") == true)
    }

    /// Every `SQLiteValue` binds and reads back unchanged with its storage class, including text with an embedded NUL
    /// and non-ASCII characters, an empty blob (which is not NULL) and NULL.
    @Test func boundValuesReadBackWithTheirStorageClass() throws {
        // Arrange
        let connection = try SQLiteConnection(path: Self.temporaryDatabasePath(), mode: .createIfMissing)
        let values: [SQLiteValue] = [.integer(-7), .real(2.5), .text("a\u{0}b é"), .blob([0, 1, 255]), .blob([]), .null]
        let statement = try connection.prepareUncached("SELECT ?, ?, ?, ?, ?, ?")
        try values.enumerated().forEach { offset, value in try statement.bind(value, at: Int32(offset + 1)) }

        // Act
        let step = try statement.step()
        let read = (0..<statement.columnCount).map { statement.column(at: $0) }

        // Assert
        #expect(step == .row)
        #expect(read == values)
    }

    /// A unique violation is the primary code `constraint` with the extended code 2067 (`SQLITE_CONSTRAINT_UNIQUE`) and
    /// SQLite's message naming the column, the parts `StoreFailure.constraint` is built from (DC 2.3).
    @Test func uniqueViolationIsClassifiedAsConstraintWithItsExtendedCode() throws {
        // Arrange
        let connection = try SQLiteConnection(path: Self.temporaryDatabasePath(), mode: .createIfMissing)
        try connection.execute("CREATE TABLE t (x INTEGER PRIMARY KEY, y TEXT NOT NULL UNIQUE) STRICT")
        try connection.execute("INSERT INTO t (y) VALUES ('same')")

        // Act
        let failure = #expect(throws: SQLiteFailure.self) {
            try connection.execute("INSERT INTO t (y) VALUES ('same')")
        }

        // Assert
        #expect(failure?.code == .constraint)
        #expect(failure?.extendedCode == 2067)
        #expect(failure?.message == "UNIQUE constraint failed: t.y")
    }

    /// A file of arbitrary bytes opens, because SQLite reads lazily, but its first statement fails with `SQLITE_NOTADB`
    /// (26), which the store maps to `corrupt` (DC 2.3).
    @Test func fileThatIsNotADatabaseIsClassifiedAsNotADatabase() throws {
        // Arrange
        let path = try Self.temporaryDatabasePath()
        try Data(repeating: 0x5A, count: 8192).write(to: URL(filePath: path))
        let connection = try SQLiteConnection(path: path, mode: .existingOnly)

        // Act
        let failure = #expect(throws: SQLiteFailure.self) {
            _ = try connection.prepareUncached("SELECT count(*) FROM sqlite_schema")
        }

        // Assert
        #expect(failure?.code == .notADatabase)
        #expect(failure?.extendedCode == 26)
    }

    /// Opening a missing file with `existingOnly` fails with `cannotOpen` and creates nothing, so readers and
    /// inspections never leave an empty database where a store was expected.
    @Test func missingFileOpenedExistingOnlyIsClassifiedAsCannotOpen() throws {
        // Arrange
        let path = try Self.temporaryDatabasePath()

        // Act
        let failure = #expect(throws: SQLiteFailure.self) {
            _ = try SQLiteConnection(path: path, mode: .existingOnly)
        }

        // Assert
        #expect(failure?.code == .cannotOpen)
        #expect(FileManager.default.fileExists(atPath: path) == false)
    }

    /// `SQLITE_CORRUPT_VTAB` (267) keeps a case of its own instead of folding into `corrupt` (11): FTS5 damage only
    /// degrades the search index, while database corruption stops or recreates the file (DC 2.3, D15).
    @Test func extendedVirtualTableCorruptionKeepsItsOwnCase() {
        // Arrange
        let extended: Int32 = 267

        // Act
        let failure = SQLiteFailure(extendedCode: extended, systemError: .none, message: "vtab")

        // Assert
        #expect(failure.code == .corruptVirtualTable)
        #expect(SQLiteFailure(extendedCode: 11, systemError: .none, message: "db").code == .corrupt)
    }

    /// After `close()`, the connection and a statement prepared on it both throw `misuse` instead of touching a freed
    /// handle, `changes()` throws rather than reporting that no row changed, and the connection reports autocommit.
    @Test func closedConnectionRefusesEveryCallWithMisuse() throws {
        // Arrange
        let connection = try SQLiteConnection(path: Self.temporaryDatabasePath(), mode: .createIfMissing)
        let statement = try connection.prepared("SELECT 1")
        connection.close()

        // Act
        let execution = #expect(throws: SQLiteFailure.self) { try connection.execute("SELECT 1") }
        let stepping = #expect(throws: SQLiteFailure.self) { _ = try statement.step() }
        let counting = #expect(throws: SQLiteFailure.self) { _ = try connection.changes() }

        // Assert
        #expect(execution?.code == .misuse)
        #expect(stepping?.code == .misuse)
        #expect(counting?.code == .misuse)
        #expect(connection.transactionState == .autocommit)
    }

    /// `changes()` counts the rows of the most recent write statement, the number compare-and-set writers check: an
    /// update matching two rows reports 2 and a following update matching none reports 0 (backbone 3.1).
    @Test func changesCountsTheRowsOfTheMostRecentWrite() throws {
        // Arrange
        let connection = try SQLiteConnection(path: Self.temporaryDatabasePath(), mode: .createIfMissing)
        try connection.execute("CREATE TABLE item (id INTEGER PRIMARY KEY, state INTEGER NOT NULL)")
        try connection.execute("INSERT INTO item (state) VALUES (0), (0), (1)")

        // Act
        try connection.execute("UPDATE item SET state = 2 WHERE state = 0")
        let matched = try connection.changes()
        try connection.execute("UPDATE item SET state = 3 WHERE state = 9")
        let unmatched = try connection.changes()

        // Assert
        #expect(matched == 2)
        #expect(unmatched == 0)
    }

    /// `prepared` returns the cached statement for the same SQL, reset and with its bindings cleared, so a reused
    /// statement never runs with the previous caller's parameters.
    @Test func cachedStatementIsResetWithBindingsClearedOnReuse() throws {
        // Arrange
        let connection = try SQLiteConnection(path: Self.temporaryDatabasePath(), mode: .createIfMissing)
        let first = try connection.prepared("SELECT ?")
        try first.bind(.integer(41), at: 1)
        _ = try first.step()

        // Act
        let second = try connection.prepared("SELECT ?")
        let step = try second.step()

        // Assert
        #expect(first === second)
        #expect(step == .row)
        #expect(second.column(at: 0) == .null)
    }

    /// Text and a blob one byte past `SQLITE_LIMIT_LENGTH` fail to bind with `tooBig` instead of trapping on a length
    /// conversion, the path a value of 2 GiB or more takes; values exactly at the limit still bind and read back.
    @Test func valuesPastTheLengthLimitFailToBindWithTooBig() throws {
        // Arrange
        let connection = try SQLiteConnection(path: Self.temporaryDatabasePath(), mode: .createIfMissing)
        try connection.setLimit(.length, to: 100)
        let statement = try connection.prepareUncached("SELECT ?, ?")

        // Act
        let text = #expect(throws: SQLiteFailure.self) {
            try statement.bind(.text(String(repeating: "a", count: 101)), at: 1)
        }
        let blob = #expect(throws: SQLiteFailure.self) {
            try statement.bind(.blob(Array(repeating: 7, count: 101)), at: 2)
        }
        try statement.bind(.text(String(repeating: "a", count: 100)), at: 1)
        try statement.bind(.blob(Array(repeating: 7, count: 100)), at: 2)
        let step = try statement.step()

        // Assert
        #expect(try connection.limit(of: .length) == 100)
        #expect(text?.code == .tooBig)
        #expect(blob?.code == .tooBig)
        #expect(step == .row)
        #expect(statement.column(at: 0) == .text(String(repeating: "a", count: 100)))
        #expect(statement.column(at: 1) == .blob(Array(repeating: 7, count: 100)))
    }
}
