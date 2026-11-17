import FabricSQLite
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The search file's `move_conversation` as version 1 creates it (search-spec-proposal.md#the-search-engine-contract; DC 3.6): a row per conversation of the
/// move's starting set carries its documents to move from the start, counts what was moved, and is done only with the
/// number of the batch that found its end, so a relaunch still knows when the store may mirror it as moved.
@Suite(.scratchDirectory)
struct MoveConversationTableTests {
    /// The search file's tables in a new file of the test's scratch folder, created as a main database.
    private static func searchFile() throws -> SQLiteConnection {
        let path = try TestScratch.newFolder(named: "move-table").appending(path: "search.sqlite").path(percentEncoded: false)
        return try searchFile(at: path)
    }

    /// The search file at `path`, its tables created if it has none.
    private static func searchFile(at path: String) throws -> SQLiteConnection {
        let connection = try SQLiteConnection(path: path, mode: .createIfMissing)
        try connection.registerFabricText()
        guard try integers("SELECT count(*) FROM sqlite_schema WHERE name = 'move_conversation'", on: connection) == [0] else {
            return connection
        }
        for statement in SearchFileModule.creation {
            try connection.execute("\(statement)")
        }
        return connection
    }

    /// Whether `sql` runs.
    private static func runs(_ sql: String, on connection: SQLiteConnection) -> Bool {
        (try? connection.execute(sql)) != nil
    }

    /// Integers a query returns, one per row.
    private static func integers(_ sql: String, on connection: SQLiteConnection) throws -> [Int64] {
        let select = try connection.prepareUncached(sql)
        var values: [Int64] = []
        while try select.step() == .row {
            if case .integer(let value) = select.column(at: 0) {
                values.append(value)
            }
        }
        return values
    }

    /// A starting-set row is written with its documents to move and starts not done with none moved; a row without
    /// its documents to move, or with a negative count or batch, is refused. Fails if the table lost the count the
    /// progress note divides by, or let a row count as done before any batch set it.
    @Test func aStartingSetRowCarriesItsDocumentsToMoveAndStartsNotDone() throws {
        // Arrange
        let file = try Self.searchFile()

        // Act
        let withCount = Self.runs("INSERT INTO move_conversation (room_id, to_move) VALUES ('!a:x', 120)", on: file)
        let withoutCount = Self.runs("INSERT INTO move_conversation (room_id) VALUES ('!b:x')", on: file)
        let negativeCount = Self.runs("INSERT INTO move_conversation (room_id, to_move) VALUES ('!c:x', -1)", on: file)
        let negativeBatch = Self.runs("INSERT INTO move_conversation (room_id, to_move, done) VALUES ('!d:x', 5, -1)", on: file)
        let started = try Self.integers("SELECT moved FROM move_conversation WHERE room_id = '!a:x'", on: file)
            + Self.integers("SELECT done FROM move_conversation WHERE room_id = '!a:x'", on: file)
        file.close()

        // Assert
        #expect(withCount)
        #expect(!withoutCount)
        #expect(!negativeCount)
        #expect(!negativeBatch)
        #expect(started == [0, 0])
    }

    /// A conversation is done with the number of the batch that found its end, which a relaunch reads back from the
    /// file (the connection closed and the file opened again), so the store still knows which checkpointed batch it
    /// waits for before it mirrors the conversation as moved; the gate's `done > 0` reads it as done, a row still
    /// walking as not done. Fails if done could only hold 1 (after a relaunch the store would mirror it too early or
    /// never).
    @Test func doneHoldsTheBatchThatFoundTheEndAcrossARelaunch() throws {
        // Arrange
        let path = try TestScratch.newFolder(named: "move-relaunch").appending(path: "search.sqlite").path(percentEncoded: false)
        let file = try Self.searchFile(at: path)
        try file.execute(
            """
            INSERT INTO move_conversation (room_id, below_event, to_move, moved) VALUES ('!a:x', 900, 120, 40);
            INSERT INTO move_conversation (room_id, below_event, to_move, moved) VALUES ('!b:x', 300, 80, 0);
            """)

        // Act
        try file.execute("UPDATE move_conversation SET done = 17, moved = 120 WHERE room_id = '!a:x'")
        file.close()
        let relaunched = try Self.searchFile(at: path)
        let doneBatches = try Self.integers("SELECT done FROM move_conversation WHERE done > 0", on: relaunched)
        let walking = try Self.integers("SELECT count(*) FROM move_conversation WHERE done = 0", on: relaunched)
        relaunched.close()

        // Assert
        #expect(doneBatches == [17])
        #expect(walking == [1])
    }
}
