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

    @Test func extendedVirtualTableCorruptionKeepsItsOwnCase() {
        // Arrange
        let extended: Int32 = 267

        // Act
        let failure = SQLiteFailure(extendedCode: extended, systemError: .none, message: "vtab")

        // Assert
        #expect(failure.code == .corruptVirtualTable)
        #expect(SQLiteFailure(extendedCode: 11, systemError: .none, message: "db").code == .corrupt)
    }

    @Test func closedConnectionRefusesEveryCallWithMisuse() throws {
        // Arrange
        let connection = try SQLiteConnection(path: Self.temporaryDatabasePath(), mode: .createIfMissing)
        let statement = try connection.prepared("SELECT 1")
        connection.close()

        // Act
        let execution = #expect(throws: SQLiteFailure.self) { try connection.execute("SELECT 1") }
        let stepping = #expect(throws: SQLiteFailure.self) { _ = try statement.step() }

        // Assert
        #expect(execution?.code == .misuse)
        #expect(stepping?.code == .misuse)
        #expect(connection.transactionState == .autocommit)
    }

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
}
