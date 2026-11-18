import CryptoKit
import FabricCore
import FabricSQLite
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Testing

/// The search file on the store's connections (DC 2.8.11): opened through `ConnectionOpener` for a writer, a
/// read-only reader and a checkpoint connection; and its key derived from the account's sealing key.
@Suite(.scratchDirectory)
struct SealedPageConnectionsTests {
    /// DC 2.8.12, two connections. A writer, a read-only reader and a checkpoint connection share one file: the reader
    /// sees each commit once it is made, the checkpoint connection copies the log into the database file, and every
    /// page of both is sealed under the one registration. Fails on state kept per connection in the layer.
    @Test func aWriterAReaderAndACheckpointConnectionShareTheFile() throws {
        // Arrange
        let files = try SealedSearchFolder.make("connections")
        let search = SearchFileAttachment(file: files.search, key: SealedKeys.key(), sealedBefore: 0)
        let writer = try SearchFileScratch.writer(files.store, search: search)
        try SealedSearchFolder.createSchema(on: writer)
        try SealedSearchFolder.insert(0 ..< 100, on: writer)
        let reader = try SearchFileScratch.reader(files.store, search: search)
        let checkpointer = try SearchFileScratch.checkpointer(files.store, search: search)

        // Act
        let first = try SealedSearchFolder.records(on: reader).count
        try SealedSearchFolder.insert(100 ..< 200, on: writer)
        let second = try SealedSearchFolder.records(on: reader).count
        let beforeCheckpoint = SealedPageVFS.work(file: files.search)?.pagesSealed ?? 0
        try checkpointer.execute("PRAGMA search.wal_checkpoint(TRUNCATE)")
        let sealedByCheckpoint = (SealedPageVFS.work(file: files.search)?.pagesSealed ?? 0) - beforeCheckpoint
        try SealedSearchFolder.insert(200 ..< 300, on: writer)
        let third = try SealedSearchFolder.records(on: reader)
        let readerAccess = try reader.fileAccess()
        var readerWrote = false
        do {
            try SealedSearchFolder.insert(300 ..< 301, on: reader)
            readerWrote = true
        } catch {
            readerWrote = false
        }

        // Assert
        #expect(first == 100)
        #expect(second == 200)
        #expect(sealedByCheckpoint > 0)
        #expect(third.count == 300)
        #expect(third[250, default: ""] == SealedCorpus.text(250))
        #expect(try SealedSearchFolder.integrityHolds(on: writer))
        #expect(readerAccess == .readOnly)
        #expect(!readerWrote)
        checkpointer.close()
        reader.close()
        writer.close()
    }

    /// DC 2.8.1, 2.8.11, and the store branch's handover. The search file created through `SearchFileAttachment` on a
    /// writer from `ConnectionOpener`, in `SearchFileModule.creationSettings`' order, then the schema's own `creation`
    /// run on the attached `search` schema, a first record and a first FTS5 row through the tokenizer `fabric`: the file
    /// is in the sealed layout with `auto_vacuum = INCREMENTAL`, `synchronous = NORMAL` and a 32 MB cache, no journal
    /// file was ever opened, and both the writer and a read-only reader (each registered the tokenizer when it attached)
    /// find the row by `MATCH`. Fails on a creation order that opens a journal, an attach that does not register the
    /// tokenizer, or settings left out.
    @Test func theSearchFileIsCreatedThroughTheAttachmentAndMatchesOnAttachedConnections() throws {
        // Arrange
        let files = try SealedSearchFolder.make("creation")
        let world = try TestStorage.world(at: files.folder)
        let search = SearchFileAttachment(file: files.search, key: SealedKeys.key(), sealedBefore: 0)
        let writer = try SearchFileScratch.writer(files.store, search: search)
        for statement in SearchFileModule.creation {
            try writer.execute(Self.qualified("\(statement)"))
        }
        let tokens = ["the", "kelvoratine", "plan"].joined(separator: "\u{1F}")

        // Act
        try writer.execute(
            """
            INSERT INTO search.search_text (rowid, t, f) VALUES (7, '\(tokens)', '');
            """)
        let written = try Self.matches("kelvoratine", on: writer)
        let reader = try SearchFileScratch.reader(files.store, search: search)
        let read = try Self.matches("kelvoratine", on: reader)
        let missing = try Self.matches("research", on: reader)
        let settings = try [
            "PRAGMA search.auto_vacuum", "PRAGMA search.synchronous", "PRAGMA search.cache_size", "PRAGMA search.page_size",
            "PRAGMA search.journal_mode",
        ].map { try SealedSearchFolder.scalar($0, on: writer) }
        let journals = world.ledger.events.filter { $0.file.hasPrefix("search.sqlite") && $0.role == .journal }
        reader.close()
        writer.close()

        // Assert
        #expect(written == [7])
        #expect(read == [7])
        #expect(missing.isEmpty)
        #expect(settings == [.integer(2), .integer(1), .integer(-32768), .integer(4096), .text("wal")])
        #expect(journals.isEmpty)
        #expect(try files.page(1).prefix(15) != Array("SQLite format 3".utf8)[...])
    }

    /// The rowids `search_text` matches for `token`.
    static func matches(_ token: String, on connection: SQLiteConnection) throws -> [Int64] {
        let statement = try connection.prepareUncached("SELECT rowid FROM search.search_text WHERE search_text MATCH ?")
        try statement.bind(.text("\"\(token)\""), at: 1)
        var rows: [Int64] = []
        while case .row = try statement.step() {
            if case .integer(let row) = statement.column(at: 0) {
                rows.append(row)
            }
        }
        return rows
    }

    /// A statement of `SearchFileModule.creation` made to create its table or index in the attached `search` schema:
    /// the module's statements name no schema, so run as written on a store connection they would create in the store.
    static func qualified(_ statement: String) -> String {
        statement
            .replacing("CREATE VIRTUAL TABLE ", with: "CREATE VIRTUAL TABLE search.")
            .replacing("CREATE TABLE ", with: "CREATE TABLE search.")
            .replacing("CREATE INDEX ", with: "CREATE INDEX search.")
    }

    /// DC 2.8.3, finding 8. The page key comes from the account's sealing key for `searchPages(generation:salt:)`:
    /// another generation or another salt is another key, so a file sealed under one does not open under the other;
    /// a key derived for any other purpose makes no page key; a salt has 16 bytes. Fails on a generation or salt left
    /// out of the derivation, or a page key from another purpose's key.
    @Test func thePageKeyIsDerivedPerGenerationAndSaltAndOnlyForPages() throws {
        // Arrange
        let keys = SwitchableKeys()
        let salt = SearchFileSalt.random()
        let first = try #require(PageKey(try keys.derivedKey(.searchPages(generation: 1, salt: salt))))
        let nextGeneration = try #require(PageKey(try keys.derivedKey(.searchPages(generation: 2, salt: salt))))
        let otherSalt = try #require(PageKey(try keys.derivedKey(.searchPages(generation: 1, salt: SearchFileSalt.random()))))
        let again = try #require(PageKey(try keys.derivedKey(.searchPages(generation: 1, salt: salt))))
        let files = try SealedPageLayerTestsFiles.closed("derived", key: first)

        // Act
        let page = try files.page(1)
        let opens = [first, nextGeneration, otherSalt, again].map { $0.opensFirstPage(page) }
        let fromIndexKey = PageKey(try keys.derivedKey(.searchIndex))

        // Assert
        #expect(opens == [true, false, false, true])
        #expect(fromIndexKey == nil)
        #expect(SearchFileSalt(bytes: [UInt8](repeating: 1, count: 15)) == nil)
        #expect(salt.bytes.count == 16)
        #expect(Mirror(reflecting: first).children.isEmpty)
        #expect(!String(describing: first).contains("generation"))
    }
}

/// Closed sealed files for tests outside the layer suite.
enum SealedPageLayerTestsFiles {
    /// A search file of 50 records under `key`, checkpointed and closed.
    static func closed(_ name: String, key: PageKey) throws -> SealedSearchFolder {
        try SealedPageLayerTests.closedFile(name, rows: 0 ..< 50, key: key)
    }
}
