import FabricCore
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Testing

/// The store's record of which search file is the account's (`SearchFileGenerations`, DC 2.8.3, 2.8.9;
/// search-spec-proposal.md#the-search-engine-contract 2): throwing a file away starts a new generation that is moved again, and a key change carries
/// the moved file and the move's position over to the copy.
@Suite(.scratchDirectory)
struct SearchFileGenerationsTests {
    /// The `search_state` of a file at generation 1 whose move finished, with a key change pending and a cursor.
    private static func movedFileWithAKeyChange(_ store: SearchStore) async throws -> (SearchFileIdentity, SearchFileIdentity) {
        try await store.write { txn throws(StoreFailure) in
            let first = try SearchFileGenerations.startNew(in: &txn)
            try txn.execute(GenerationsBlobWrite.value, Parameters(SearchStateKey.moved.rawValue, first.salt.bytes), effect: .bookkeeping)
            try txn.execute(GenerationsIntegerWrite.value, Parameters(SearchStateKey.buildCursor.rawValue, Int64(4_242)), effect: .bookkeeping)
            try txn.execute(GenerationsIntegerWrite.value, Parameters(SearchStateKey.appliedCommit.rawValue, Int64(77)), effect: .bookkeeping)
            let next = try SearchFileGenerations.beginKeyChange(in: &txn)
            return (first, next)
        }
    }

    /// `bytes` as SQLite's `hex()` writes them.
    private static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { byte in
            let digits = Array("0123456789ABCDEF")
            return String([digits[Int(byte >> 4)], digits[Int(byte & 0xF)]])
        }.joined()
    }

    /// The values of `search_state` by key: blobs in hex, integers in decimal.
    private static func state(_ store: SearchStore) async throws -> [String: String] {
        try await store.read { snapshot throws(StoreFailure) in
            var values: [String: String] = [:]
            for row in try snapshot.query(GenerationsStateDump.all, NoBindings()) {
                values[row.key] = row.value
            }
            return values
        }
    }

    /// A new file gets a generation past every recorded one (the pending key change's included) and a salt of its own;
    /// the key change, the moved file, the cursor and the applied commit are cleared, so it is moved again. Fails if
    /// a damaged file's replacement kept the old salt (it would open under the old key) or the moved mark.
    @Test func aNewFileGetsAGenerationPastEveryRecordedOneAndIsMovedAgain() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let (first, next) = try await Self.movedFileWithAKeyChange(store)

        // Act
        let fresh = try await store.write { txn throws(StoreFailure) in try SearchFileGenerations.startNew(in: &txn) }
        let state = try await Self.state(store)

        // Assert
        #expect(first.generation == 1)
        #expect(next.generation == 2)
        #expect(fresh.generation == 3)
        #expect(fresh.salt != first.salt && fresh.salt != next.salt)
        #expect(Set(state.keys) == [SearchStateKey.generation.rawValue, SearchStateKey.salt.rawValue])
        await store.close()
    }

    /// A key change's promotion makes the next file the file and the old one the previous; the moved mark, which named
    /// the old file by its salt, now names the copy, and the move's cursor and the applied commit stay. Fails if the
    /// moved mark stayed on the old salt (a finished move would run again after every key change).
    @Test func aKeyChangeCarriesTheMovedFileAndTheMovesPositionOver() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let (first, next) = try await Self.movedFileWithAKeyChange(store)

        // Act
        let (current, previous, pending) = try await store.write { txn throws(StoreFailure) in
            try SearchFileGenerations.promote(in: &txn)
            return (try SearchFileGenerations.current(in: txn), try SearchFileGenerations.previous(in: txn), try SearchFileGenerations.pending(in: txn))
        }
        let state = try await Self.state(store)

        // Assert
        #expect(current == next)
        #expect(previous == first)
        #expect(pending == nil)
        #expect(state[SearchStateKey.moved.rawValue] == Self.hex(next.salt.bytes))
        #expect(state[SearchStateKey.buildCursor.rawValue] == "4242")
        #expect(state[SearchStateKey.appliedCommit.rawValue] == "77")
        await store.close()
    }

    /// Fails if replacing the index leaves the old key recorded after promotion made it the previous key.
    @Test func aReplacementForgetsThePreviousGenerationAfterPromotion() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let (original, promoted) = try await Self.movedFileWithAKeyChange(store)
        try await store.write { txn throws(StoreFailure) in try SearchFileGenerations.promote(in: &txn) }
        let previous = try await store.write { txn throws(StoreFailure) in try SearchFileGenerations.previous(in: txn) }

        // Act
        let replacement = try await store.write { txn throws(StoreFailure) in try SearchFileGenerations.startNew(in: &txn) }
        let state = try await Self.state(store)

        // Assert
        #expect(previous == original)
        #expect(promoted.generation == 2)
        #expect(replacement.generation == 3)
        #expect(Set(state.keys) == [SearchStateKey.generation.rawValue, SearchStateKey.salt.rawValue])
        await store.close()
    }

    /// A move that had not finished stays unfinished across a key change: the moved mark named another file and is
    /// not given to the copy. Fails if promotion marked the copy moved whatever the mark said.
    @Test func anUnfinishedMoveStaysUnfinishedAcrossAKeyChange() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let other: [UInt8] = Array(repeating: 9, count: 16)
        _ = try await Self.movedFileWithAKeyChange(store)
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(GenerationsBlobWrite.value, Parameters(SearchStateKey.moved.rawValue, other), effect: .bookkeeping)
        }

        // Act
        try await store.write { txn throws(StoreFailure) in try SearchFileGenerations.promote(in: &txn) }
        let state = try await Self.state(store)

        // Assert
        #expect(state[SearchStateKey.moved.rawValue] == Self.hex(other))
        await store.close()
    }
}

/// One blob value of `search_state`.
private enum GenerationsBlobWrite: StoreStatement {
    /// By key.
    case value

    /// The key and the value.
    typealias Bindings = Parameters<String, [UInt8]>

    /// The SQL.
    var sql: StaticString { "INSERT OR REPLACE INTO search_state (key, value) VALUES (?1, ?2)" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// One integer value of `search_state`.
private enum GenerationsIntegerWrite: StoreStatement {
    /// By key.
    case value

    /// The key and the value.
    typealias Bindings = Parameters<String, Int64>

    /// The SQL.
    var sql: StaticString { "INSERT OR REPLACE INTO search_state (key, value) VALUES (?1, ?2)" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// One `search_state` row, its value as text.
private struct GenerationsStateRow: SQLRowDecodable, Sendable {
    /// The key.
    let key: String
    /// The value: a blob in hex, an integer in decimal.
    let value: String

    /// Decodes `key, value`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = try row.text(0)
        value = try row.text(1)
    }
}

/// Every `search_state` row.
private enum GenerationsStateDump: StoreQuery {
    /// All rows.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One row.
    typealias Row = GenerationsStateRow

    /// The SQL.
    var sql: StaticString {
        "SELECT key, CASE typeof(value) WHEN 'blob' THEN hex(value) ELSE CAST(value AS TEXT) END FROM search_state ORDER BY key"
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}
