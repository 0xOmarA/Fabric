import FabricCore
import FabricSQLite
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// Opening the account's search file when the account opens (`SearchFileOpening`): the first open records a first
/// generation and creates the file through its attachment; later opens find it; a file no recorded key opens, or one
/// that holds less than the store saw durable, is thrown away and created again under a new generation.
@Suite(.scratchDirectory)
struct SearchFileOpeningTests {
    /// The opening's connection: a scratch main database beside the store, the search file attached for writing.
    private static func connect(_ store: SearchStore) -> @Sendable (SearchFileAttachment) throws(StoreFailure) -> SQLiteConnection {
        let main = store.location.paths.directory.appending(path: "opening-main.sqlite")
        return { attachment throws(StoreFailure) in try SearchFileScratch.writer(main, search: attachment) }
    }

    /// Opens the search file of `store`.
    private static func open(_ store: SearchStore) async throws -> SearchFileOpening.Opened {
        try await SearchFileOpening.open(paths: store.location.paths, state: SearchStoreState(store), connect: Self.connect(store))
    }

    /// Writes `value` as the file's `appliedCommit` through an opened attachment.
    private static func fileCommit(_ value: Int64, of opened: SearchFileOpening.Opened, in store: SearchStore) throws {
        try Self.meta(SearchMetaKey.appliedCommit, value, of: opened, in: store)
    }

    /// Writes `value` under `key` in the file's `search_meta` through an opened attachment.
    private static func meta(_ key: SearchMetaKey, _ value: Int64, of opened: SearchFileOpening.Opened, in store: SearchStore) throws {
        let connection = try Self.connect(store)(opened.attachment)
        defer { connection.close() }
        try connection.execute("INSERT OR REPLACE INTO search.search_meta (key, value) VALUES ('\(key.rawValue)', \(value))")
    }

    /// The first open of an account creates its file at generation 1 with the module's tables; the next open finds
    /// the same file. Fails if an open created a second file, or the first left the account without one.
    @Test func theFirstOpenCreatesTheFileAndTheNextFindsIt() async throws {
        // Arrange
        let store = try await SearchStore.make()

        // Act
        let first = try await Self.open(store)
        let second = try await Self.open(store)

        // Assert
        #expect(first.outcome == .created)
        #expect(first.identity.generation == 1)
        #expect(second.outcome == .opened)
        #expect(second.identity == first.identity)
        #expect(FileManager.default.fileExists(atPath: store.location.paths.searchFile.path(percentEncoded: false)))
        await store.close()
    }

    /// A file under a key the store no longer records (its record changed, as after a crash between recording a new
    /// file and throwing the old one away) is thrown away and created again. Fails if the open used or kept a file
    /// it cannot read.
    @Test func aFileNoRecordedKeyOpensIsReplaced() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let first = try await Self.open(store)
        _ = try await store.write { txn throws(StoreFailure) in try SearchFileGenerations.startNew(in: &txn) }

        // Act
        let replaced = try await Self.open(store)
        let after = try await Self.open(store)

        // Assert
        #expect(replaced.outcome == .replaced(.unknownKey))
        #expect(replaced.identity != first.identity)
        #expect(after.outcome == .opened)
        #expect(after.identity == replaced.identity)
        await store.close()
    }

    /// A file that holds less than the store saw durable (its applied commit below the store's mark) is thrown away;
    /// one ahead of the store's mark, as every file is between checkpoints, is kept. Fails if a file behind the store
    /// were kept (messages the store counts as searchable would be missing) or one ahead were thrown away (every
    /// launch would rebuild).
    @Test func aFileBehindTheStoreIsReplacedAndOneAheadIsKept() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let first = try await Self.open(store)
        try Self.fileCommit(60, of: first, in: store)
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(OpeningStateWrite.integer, Parameters(SearchStateKey.appliedCommit.rawValue, Int64(50)), effect: .bookkeeping)
        }

        // Act
        let ahead = try await Self.open(store)
        try Self.fileCommit(40, of: ahead, in: store)
        let behind = try await Self.open(store)

        // Assert
        #expect(ahead.outcome == .opened)
        #expect(behind.outcome == .replaced(.behindTheStore))
        #expect(behind.identity.generation == first.identity.generation + 1)
        await store.close()
    }

    /// The count of sealed writes the file records is the count its connections start from: the open's check attaches
    /// with 0, reads the file's count, and returns an attachment carrying it, which the layer takes as the higher of
    /// the two (DC 2.8.4); at 2^31 a key change is due. Fails if the open handed out 0 or the layer kept the check's 0
    /// (the key's budget would run short by what the file records).
    @Test func theOpenedAttachmentStartsFromTheFilesCountOfSealedWrites() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let first = try await Self.open(store)
        try Self.meta(SearchMetaKey.sealedWrites, 2_147_483_648, of: first, in: store)

        // Act
        let reopened = try await Self.open(store)
        let connection = try Self.connect(store)(reopened.attachment)
        let state = SealedPageVFS.writeState(file: store.location.paths.searchFile)
        connection.close()

        // Assert
        #expect(reopened.attachment.sealedBefore == 2_147_483_648)
        #expect(state == .keyChangeDue)
        await store.close()
    }

    /// The search side's readers attach the opened file read-only as `search`, so one snapshot reads the search file and
    /// the store together, and its page requests count the reads of both files from the snapshot's start. Fails if the
    /// pool did not attach the file (its table would not exist) or the count missed the snapshot's reads.
    @Test func theSearchReadersReadBothFilesInOneSnapshot() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let opened = try await Self.open(store)
        let readers = try ReaderPool(
            store: store.location, connections: try ReaderCount(1), profile: .host, sealing: FixedKeys(), searchFile: opened.attachment)

        // Act
        let read = try await readers.read { snapshot throws(StoreFailure) in
            let before = snapshot.pageRequests
            let records = try snapshot.query(BothFilesProbe.searchRecords, NoBindings()).first ?? -1
            let state = try snapshot.query(BothFilesProbe.searchState, NoBindings()).first ?? -1
            return [before, records, state, snapshot.pageRequests]
        }.value

        // Assert
        #expect(read[0] == 0)
        #expect(read[1] == 0)
        #expect(read[2] >= 2)
        #expect(read[3] > 0)
        await store.close()
    }

    /// The search readers carry the index's word list (spelling help SP2): words written into `search_text` through the
    /// writer's column encoding come back with the number of messages holding each, the most held first, and the file's
    /// applied commit reads beside them; a form, an accented spelling and the field column never come back as words.
    /// Fails if the vocabulary were not made before the reader turned `query_only` (the read would fail), or if marked
    /// tokens counted as words.
    @Test func theSearchReadersListTheIndexsWordsWithTheirCounts() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let opened = try await Self.open(store)
        let writer = try Self.connect(store)(opened.attachment)
        let messages: [[IndexToken]] = [
            [
                IndexToken(position: 0, mark: .word, text: "hello"), IndexToken(position: 0, mark: .form, text: "hell"),
                IndexToken(position: 1, mark: .word, text: "world"),
            ],
            [IndexToken(position: 0, mark: .word, text: "hello"), IndexToken(position: 0, mark: .accented, text: "héllo")],
            [IndexToken(position: 0, mark: .word, text: "there")],
        ]
        let insert = try writer.prepareUncached("INSERT INTO search.search_text (rowid, t, f) VALUES (?1, ?2, ?3)")
        for (index, tokens) in messages.enumerated() {
            try insert.bind(.integer(Int64(index + 1)), at: 1)
            try insert.bind(.text(try SearchTextColumns.text(tokens)), at: 2)
            try insert.bind(.text("fieldword"), at: 3)
            _ = try insert.step()
            try insert.reset()
        }
        try writer.execute("INSERT OR REPLACE INTO search.search_meta (key, value) VALUES ('appliedCommit', 5)")
        writer.close()
        let readers = try ReaderPool(
            store: store.location, connections: try ReaderCount(1), profile: .host, sealing: FixedKeys(), searchFile: opened.attachment)

        // Act
        let read = try await readers.read { snapshot throws(StoreFailure) in
            (try SearchFileWords.read(minLength: 1, maxLength: 32, limit: 10, in: snapshot), try SearchFileWords.appliedCommit(in: snapshot))
        }.value
        await store.close()

        // Assert
        #expect(read.0 == [
            SearchFileWord(word: "hello", messages: 2), SearchFileWord(word: "there", messages: 1), SearchFileWord(word: "world", messages: 1),
        ])
        #expect(read.1 == 5)
    }

    /// A file whose pages fail to authenticate past its first page is thrown away and created again. Fails if the open
    /// used a damaged file or failed instead of replacing it.
    @Test func aDamagedFileIsReplaced() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let first = try await Self.open(store)
        try Self.fileCommit(1, of: first, in: store)
        let file = store.location.paths.searchFile
        var bytes = try Data(contentsOf: file)
        for index in stride(from: 4_096, to: bytes.count, by: 1) {
            bytes[index] ^= 0x5A
        }
        try bytes.write(to: file)

        // Act
        let replaced = try await Self.open(store)

        // Assert
        #expect(bytes.count > 4_096)
        #expect(replaced.outcome == .replaced(.damaged))
        await store.close()
    }
}

/// The store's writer as the opening writes `search_state` through it.
struct SearchStoreState: SearchFileStateWriting {
    /// The store's writer.
    let writer: FencedWriter

    /// The state of `store`.
    init(_ store: SearchStore) {
        writer = store.writer
    }

    /// One write transaction of the store's writer.
    func writeSearchState<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws(StoreFailure) -> Value {
        try await writer.write(.commandImport(TraceID.random()), context: SearchStore.context, body).value
    }
}

/// One integer value of `search_state`.
private enum OpeningStateWrite: StoreStatement {
    /// By key.
    case integer

    /// The key and the value.
    typealias Bindings = Parameters<String, Int64>

    /// The SQL.
    var sql: StaticString { "INSERT OR REPLACE INTO search_state (key, value) VALUES (?1, ?2)" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Counts in each of the two files a search reader's snapshot reads.
private enum BothFilesProbe: StoreQuery {
    /// The search file's records.
    case searchRecords
    /// The store's search state rows.
    case searchState

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .searchRecords: "SELECT count(*) FROM search.search_record"
        case .searchState: "SELECT count(*) FROM search_state"
        }
    }
    /// The module of each table.
    var module: SchemaModuleID {
        switch self {
        case .searchRecords: .searchFile
        case .searchState: .search
        }
    }
}
