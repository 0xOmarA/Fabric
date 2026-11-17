import CryptoKit
import FabricSQLite
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Testing

/// Two rules of the sealed layer the search store's author found unmet on 47d19af206: a registration under a key
/// already registered takes a higher stored count of sealed writes and never lowers the total (DC 2.8.4); a page that
/// lies wholly past the database file's end reads as zeros, as SQLite reads it from any file, while a page only partly
/// there stays a data error (DC 2.8.7).
@Suite(.scratchDirectory)
struct SealedPageCountAndShortReadTests {
    /// DC 2.8.4. With a budget of a key change at 100 sealed writes and refusal at 160: a file attached with a count of 0
    /// and written a little is within budget; attached again under the same key with the count the file records (150),
    /// the key change is due; attached again with a lower count (10), the total does not drop; attached with 159, the
    /// next write is refused while every record still reads. Fails on a registration under an existing key that
    /// ignores or lowers the count (deliberate mistake 9), which would let the key pass its limit.
    @Test func aRepeatedRegistrationTakesAHigherCountAndNeverLowersIt() throws {
        // Arrange
        let budget = SealedWriteBudget(keyChangeAt: 100, refusedAt: 160)
        let files = try SealedSearchFolder.make("count")
        let writer = try files.open(key: SealedKeys.key(), budget: budget)
        try SealedSearchFolder.createSchema(on: writer)
        try SealedSearchFolder.insert(0 ..< 5, on: writer)
        func state() -> SealedWriteState? { SealedPageVFS.writeState(file: files.search) }
        func register(_ count: UInt64) throws {
            try SealedPageVFS.register(file: files.search, key: SealedKeys.key(), sealedBefore: count, budget: budget)
        }

        // Act
        let first = state()
        try register(150)
        let raised = state()
        try register(10)
        let afterLower = state()
        try register(159)
        var refused = false
        do {
            try SealedSearchFolder.insert(5 ..< 60, on: writer)
        } catch {
            refused = true
            try? writer.execute("ROLLBACK")
        }
        let rows = try SealedSearchFolder.records(on: writer).count
        writer.close()

        // Assert
        #expect(first == .withinBudget)
        #expect(raised == .keyChangeDue)
        #expect(afterLower == .keyChangeDue)
        #expect(refused)
        #expect(rows == 5)
    }

    /// DC 2.8.7, the store author's case (job 1117-153231-94af). The search file created through the attachment on a
    /// writer from `ConnectionOpener`, the schema's own tables and its version created in it in one transaction, as the
    /// store's attachment creates them, then more tables and an FTS5 table created
    /// after them on the same connection (with `auto_vacuum`, a new root page is relocated, and SQLite reads pages below
    /// its size that lie past the file's end): every statement passes, the records read back on the writer and on a
    /// reader, and both integrity checks pass. Fails on a layer that takes every short read for a truncation.
    @Test func tablesCreatedAfterTheSchemasOwnReadPagesPastTheEndAsZeros() throws {
        // Arrange
        let files = try SealedSearchFolder.make("past-the-end")
        let search = SearchFileAttachment(file: files.search, key: SealedKeys.key(), sealedBefore: 0)
        let writer = try SearchFileScratch.writer(files.store, search: search)
        let tables = SearchFileModule.creation.map { SealedPageConnectionsTests.qualified("\($0)") + ";" }.joined(separator: "\n")
        try writer.execute("BEGIN;\n" + tables + "\nPRAGMA search.user_version = 1;\nCOMMIT;")

        // Act
        try SealedSearchFolder.createSchema(on: writer)
        try SealedSearchFolder.insert(0 ..< 200, on: writer)
        let reader = try SearchFileScratch.reader(files.store, search: search)
        let read = try SealedSearchFolder.records(on: reader).count
        let intact = try SealedSearchFolder.integrityHolds(on: writer)
        let closed = SealedPageVFS.refusesChanges(file: files.search)
        reader.close()
        writer.close()

        // Assert
        #expect(read == 200)
        #expect(intact)
        #expect(closed == false)
    }

    /// DC 2.8.7. The database file cut inside its last page (a torn page, not a page past the end): the layer refuses the
    /// page and closes the file to changes, and the reading fails, as `SQLITE_IOERR_DATA` or, where the page is the FTS
    /// index's and only `integrity_check` reads it, as a page it reports it could not get. Fails on a layer that reads a partly present
    /// page as zeros (deliberate mistake 10), which would hand SQLite a page that never existed.
    @Test func aTornLastPageIsADataErrorNotZeros() throws {
        // Arrange
        let files = try SealedPageLayerTests.closedFile("torn-last", rows: 0 ..< 300)
        let size = try Data(contentsOf: files.search).count
        let handle = try FileHandle(forWritingTo: files.search)
        try handle.truncate(atOffset: UInt64(size - 1000))
        try handle.close()
        SealedPageVFS.forget(file: files.search)

        // Act
        var code: Int32?
        var intact = true
        do {
            let connection = try files.open(key: SealedKeys.key(), access: .write(.existingFile))
            defer { connection.close() }
            _ = try SealedSearchFolder.records(on: connection)
            intact = try SealedSearchFolder.integrityHolds(on: connection)
        } catch {
            code = SealedPageLayerTests.code(of: error)
        }
        let closed = SealedPageVFS.refusesChanges(file: files.search)

        // Assert
        #expect(code == SealedPageLayerTests.ioErrorData || (code == nil && !intact))
        #expect(closed == true)
    }
}
