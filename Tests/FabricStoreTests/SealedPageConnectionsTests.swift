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
        #expect(third[250] == SealedCorpus.text(250))
        #expect(try SealedSearchFolder.integrityHolds(on: writer))
        #expect(readerAccess == .readOnly)
        #expect(!readerWrote)
        checkpointer.close()
        reader.close()
        writer.close()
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
