import Foundation
import Testing

import FabricSQLite
import FabricTestScratch
import FabricTestScratchTesting

/// The FTS5 bridge (`FTS5Bridge`): the tokenizer `fabric` gives a U+001D-marked token its predecessor's position, and
/// `fabric_instances` reports each matched instance's phrase, column and position (search engine options 4.5).
@Suite(.scratchDirectory)
struct FTS5BridgeTests {
    /// A connection with the bridge registered and one FTS5 table over the tokenizer.
    private static func table() throws -> SQLiteConnection {
        let path = try TestScratch.newFolder(named: "fts5").appending(path: "bridge.sqlite").path(percentEncoded: false)
        let connection = try SQLiteConnection(path: path, mode: .createIfMissing)
        try connection.registerFabricText()
        try connection.execute("CREATE VIRTUAL TABLE doc USING fts5(t, f, tokenize='fabric', detail=full)")
        return connection
    }

    /// Inserts row `rowid` with columns `t` and `f`.
    private static func insert(_ connection: SQLiteConnection, _ rowid: Int64, t: String, f: String = "") throws {
        let statement = try connection.prepareUncached("INSERT INTO doc(rowid, t, f) VALUES (?1, ?2, ?3)")
        try statement.bind(.integer(rowid), at: 1)
        try statement.bind(.text(t), at: 2)
        try statement.bind(.text(f), at: 3)
        _ = try statement.step()
    }

    /// The rows `match` finds, newest first, each with its decoded instances (phrase, column, position).
    private static func instances(_ connection: SQLiteConnection, _ match: String) throws -> [Int64: [[Int]]] {
        let statement = try connection.prepareUncached(
            "SELECT rowid, fabric_instances(doc) FROM doc WHERE doc MATCH ?1 ORDER BY rowid DESC")
        try statement.bind(.text(match), at: 1)
        var rows: [Int64: [[Int]]] = [:]
        while try statement.step() == .row {
            guard case .integer(let rowid) = statement.column(at: 0) else {
                continue
            }
            var bytes: [UInt8] = []
            if case .blob(let blob) = statement.column(at: 1) {
                bytes = blob
            }
            rows[rowid] = stride(from: 0, to: bytes.count, by: 7).map { start in
                [
                    Int(bytes[start]) | Int(bytes[start + 1]) << 8, Int(bytes[start + 2]),
                    Int(bytes[start + 3]) | Int(bytes[start + 4]) << 8 | Int(bytes[start + 5]) << 16
                        | Int(bytes[start + 6]) << 24,
                ]
            }
        }
        return rows
    }

    /// A U+001D-marked token sits at the previous token's position, and the next plain token at the next position.
    /// Fails if the tokenizer drops `FTS5_TOKEN_COLOCATED` (`x` would be at 1 and `b` at 2), or keeps the mark byte in
    /// the token (`x` would match nothing).
    @Test func colocatedTokenSharesThePreviousPosition() throws {
        // Arrange
        let connection = try Self.table()
        try Self.insert(connection, 1, t: "a\u{1F}\u{1D}x\u{1F}b")

        // Act
        let x = try Self.instances(connection, "t : \"x\"")
        let b = try Self.instances(connection, "t : \"b\"")

        // Assert
        #expect(x[1] == [[0, 0, 0]])
        #expect(b[1] == [[0, 0, 1]])
    }

    /// A query string is cut like a row, so `"a␟b"` is the phrase `a` then `b`, and a colocated token stands in for
    /// its word in a phrase. Fails if query strings are not cut at U+001F (the phrase would be one unknown token).
    @Test func queryStringsAreCutIntoPhrases() throws {
        // Arrange
        let connection = try Self.table()
        try Self.insert(connection, 1, t: "a\u{1F}\u{1D}x\u{1F}b")

        // Act
        let inOrder = try Self.instances(connection, "t : \"a\u{1F}b\"")
        let throughColocated = try Self.instances(connection, "t : \"x\u{1F}b\"")
        let reversed = try Self.instances(connection, "t : \"b\u{1F}a\"")

        // Assert
        #expect(inOrder[1] == [[0, 0, 0]])
        #expect(throughColocated[1] == [[0, 0, 0]])
        #expect(reversed.isEmpty)
    }

    /// Instances carry the phrase number in expression order and the column: the second phrase of `"b" OR "a"` is
    /// `a`, and a field column match reports column 1. Fails if the function swaps fields or the byte order.
    @Test func instancesReportPhraseColumnAndPosition() throws {
        // Arrange
        let connection = try Self.table()
        try Self.insert(connection, 7, t: "a\u{1F}c\u{1F}b", f: "k:1\u{1F}c:!room")

        // Act
        let rows = try Self.instances(connection, "(t : \"b\" OR t : \"a\") AND f : \"c:!room\"")

        // Assert
        #expect(rows[7]?.sorted { $0.lexicographicallyPrecedes($1) } == [[0, 0, 2], [1, 0, 0], [2, 1, 1]])
    }

    /// Without the bridge FTS5 cannot open a table over `fabric`: the registration is what makes the search file
    /// usable, on every connection. Fails if the tokenizer were found some other way (a stale global registration).
    @Test func tableNeedsTheBridgeOnItsConnection() throws {
        // Arrange
        let path = try TestScratch.newFolder(named: "fts5").appending(path: "plain.sqlite").path(percentEncoded: false)
        let connection = try SQLiteConnection(path: path, mode: .createIfMissing)

        // Act
        let failure = #expect(throws: SQLiteFailure.self) {
            try connection.execute("CREATE VIRTUAL TABLE doc USING fts5(t, tokenize='fabric')")
        }

        // Assert
        #expect(failure?.message.contains("fabric") == true)
    }
}
