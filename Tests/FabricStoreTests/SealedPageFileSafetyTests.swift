import CryptoKit
import FabricSQLite
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Testing

/// The three faults the review of DC 2.8 ranked first, closed before anything relies on the layer: a link that sends
/// the index into the store (finding 1), a planted journal played back and sealed (finding 2), and a trial open under a
/// wrong key that loses the log (finding 4).
@Suite(.scratchDirectory)
struct SealedPageFileSafetyTests {
    /// DC 2.8.6, finding 1. `search.sqlite` as a symbolic link to the store, as a link to a file outside the folder, as
    /// a hard link to the store made before registration and one made after it, a hard link made after registration to
    /// a store that is still empty (where neither the attach's layout check nor the opening check can tell), and a link
    /// planted at `-shm`: every open is refused, and the store and the outside file keep their bytes. Fails on a layer that decides by name
    /// (deliberate mistake 7: the identity checks and `SQLITE_OPEN_NOFOLLOW` removed, after which the record text is
    /// written into the store in clear).
    @Test func aLinkInPlaceOfTheSearchFileIsRefused() throws {
        // Arrange
        let outsideFolder = try TestScratch.newFolder(named: "outside")
        let outside = outsideFolder.appending(path: "elsewhere.sqlite")
        try Data("outside".utf8).write(to: outside)
        var accepted: [String] = []
        let cases: [(String, (SealedSearchFolder) throws -> Void, Bool, Bool)] = [
            ("symbolic link to the store", { files in
                try FileManager.default.createSymbolicLink(at: files.search, withDestinationURL: files.store)
            }, false, false),
            ("symbolic link outside the folder", { files in
                try FileManager.default.createSymbolicLink(at: files.search, withDestinationURL: outside)
            }, false, false),
            ("hard link to the store", { files in
                try FileManager.default.linkItem(at: files.store, to: files.search)
            }, false, false),
            ("hard link to the store after registration", { files in
                try FileManager.default.linkItem(at: files.store, to: files.search)
            }, true, false),
            ("hard link to an empty store after registration", { files in
                try FileManager.default.linkItem(at: files.store, to: files.search)
            }, true, true),
        ]

        // Act
        for (index, entry) in cases.enumerated() {
            let files = try SealedSearchFolder.make("link-\(index)")
            if entry.3 {
                _ = FileManager.default.createFile(atPath: files.store.path(percentEncoded: false), contents: nil)
            } else {
                try Self.makeStore(files)
            }
            let before = SealedSearchFolder.digest(files.store)
            let attachment = SearchFileAttachment(file: files.search, key: SealedKeys.key(), sealedBefore: 0)
            if entry.2 {
                try attachment.register(store: files.store)
            }
            try entry.1(files)
            do {
                if !entry.2 {
                    try attachment.register(store: files.store)
                }
                let connection = try SQLiteConnection(
                    path: SealedPageVFS.resolvedPath(files.store), mode: .createIfMissing, fileSystem: .sealedPages)
                defer { connection.close() }
                try connection.execute("PRAGMA temp_store = MEMORY")
                try attachment.attach(to: connection, access: .write(.createIfMissing))
                try SealedSearchFolder.createSchema(on: connection)
                try SealedSearchFolder.insert(0 ..< 10, on: connection)
                accepted.append(entry.0)
            } catch {
                // Refused, as it must be.
            }
            if SealedSearchFolder.digest(files.store) != before {
                accepted.append("\(entry.0): the store changed")
            }
        }
        let shm = try SealedPageLayerTests.closedFile("link-shm", rows: 0 ..< 20)
        let target = outsideFolder.appending(path: "index.shm")
        try FileManager.default.createSymbolicLink(
            at: shm.folder.appending(path: "search.sqlite-shm"), withDestinationURL: target)
        var shmOpened = false
        do {
            let connection = try shm.open(key: SealedKeys.key(), access: .write(.existingFile))
            _ = try SealedSearchFolder.records(on: connection)
            connection.close()
            shmOpened = true
        } catch {
            shmOpened = false
        }

        // Assert
        #expect(accepted.isEmpty, "\(accepted)")
        #expect(try Data(contentsOf: outside) == Data("outside".utf8))
        #expect(!shmOpened)
        #expect(!FileManager.default.fileExists(atPath: target.path(percentEncoded: false)))
    }

    /// DC 2.8.6, finding 2. A valid hot rollback journal holding a forged page 1 and page 2 in plaintext, planted beside
    /// a sealed file with an empty WAL: the open shows the old records, seals no page, and the journal is gone, deleted
    /// unread. Fails on journal reads forwarded or the journal answered as present (deliberate mistake 3), after which
    /// SQLite plays the forged pages back and the layer seals them under the real key.
    @Test func aPlantedJournalIsDeletedUnreadNeverPlayedBack() throws {
        // Arrange
        let files = try SealedPageLayerTests.closedFile("journal-plant", rows: 0 ..< 40)
        let forged = try Self.forgedPages()
        let journal = files.folder.appending(path: "search.sqlite-journal")
        try Self.hotJournal(pages: forged, initialPages: 2).write(to: journal)
        try Data().write(to: files.folder.appending(path: "search.sqlite-wal"))
        SealedPageVFS.forget(file: files.search)

        // Act
        let connection = try files.open(key: SealedKeys.key(), access: .write(.existingFile))
        let rows = try SealedSearchFolder.records(on: connection)
        let forgedTable = try SealedSearchFolder.scalar(
            "SELECT count(*) FROM search.sqlite_schema WHERE name = 'forged'", on: connection)
        let work = SealedPageVFS.work(file: files.search)
        connection.close()

        // Assert
        #expect(rows.count == 40)
        #expect(forgedTable == .integer(0))
        #expect(work?.pagesSealed == 0)
        #expect(work?.journalsDeleted == 1)
        #expect(!FileManager.default.fileExists(atPath: journal.path(percentEncoded: false)))
    }

    /// DC 2.8.7, finding 4. Commits not yet checkpointed into the database file; the file opened and closed under
    /// another account's key, under the next generation and under another salt (another key's bytes): each open is
    /// refused at page 1, after one authentication failure and no frame read, and reopening under the right key gives
    /// back every record. Then the database file emptied to 0 bytes with the log still full (where only the first
    /// frame can tell the key), attached by a plain `ATTACH` with no layout check in front: a wrong key's open is
    /// refused and the log keeps every byte. Fails on a trial open that reaches recovery and truncates the log at close
    /// (deliberate mistake 8: the opening check removed).
    @Test func aWrongKeyNeitherReadsNorLosesTheLog() throws {
        // Arrange
        let files = try SealedSearchFolder.make("wrong-key-log")
        let writer = try files.open(key: SealedKeys.key(), keepLogOnClose: true)
        try SealedSearchFolder.createSchema(on: writer)
        for commit in 0 ..< 4 {
            try SealedSearchFolder.insert(commit * 25 ..< commit * 25 + 25, on: writer)
        }
        writer.close()
        let log = files.folder.appending(path: "search.sqlite-wal")
        let logBefore = SealedSearchFolder.digest(log)
        let wrongKeys = [
            ("account", SealedKeys.key(account: 2)), ("generation", SealedKeys.key(generation: 2)),
            ("salt", PageKey(key: SymmetricKey(data: [UInt8](repeating: 77, count: 32)), generation: 1)),
        ]

        // Act
        var outcomes: [String] = []
        for (name, key) in wrongKeys {
            var opened = false
            do {
                let connection = try files.open(key: key, access: .write(.existingFile))
                _ = try? SealedSearchFolder.records(on: connection)
                connection.close()
                opened = true
            } catch {
                opened = false
            }
            let work = SealedPageVFS.work(file: files.search) ?? SealedPageWork()
            outcomes.append(
                "\(name): \(opened ? "opened" : "refused"), \(work.authenticationFailures) failure, \(work.pagesOpened) opened")
        }
        let logAfter = SealedSearchFolder.digest(log)
        let emptied = try files.copy("wrong-key-emptied")
        let emptiedLog = emptied.folder.appending(path: "search.sqlite-wal")
        try Data().write(to: emptied.search)
        let emptiedBefore = SealedSearchFolder.digest(emptiedLog)
        var emptiedOpened = false
        do {
            // A plain ATTACH, as a diagnostic would make it: no layout check of the attachment stands in front.
            try SearchFileAttachment(file: emptied.search, key: SealedKeys.key(account: 2), sealedBefore: 0)
                .register(store: emptied.store)
            let connection = try SQLiteConnection(
                path: SealedPageVFS.resolvedPath(emptied.store), mode: .createIfMissing, fileSystem: .sealedPages)
            defer { connection.close() }
            try connection.execute("PRAGMA temp_store = MEMORY")
            try connection.execute("ATTACH '\(SealedPageVFS.resolvedPath(emptied.search))' AS search")
            _ = try SealedSearchFolder.scalar("SELECT count(*) FROM search.sqlite_schema", on: connection)
            emptiedOpened = true
        } catch {
            emptiedOpened = false
        }
        let emptiedAfter = SealedSearchFolder.digest(emptiedLog)
        let right = try files.open(key: SealedKeys.key(), access: .write(.existingFile))
        let rows = try SealedSearchFolder.records(on: right)
        right.close()

        // Assert
        #expect(outcomes == [
            "account: refused, 1 failure, 0 opened", "generation: refused, 1 failure, 0 opened",
            "salt: refused, 1 failure, 0 opened",
        ])
        #expect(logBefore != nil)
        #expect(logAfter == logBefore)
        #expect(rows.count == 100)
        #expect(!emptiedOpened)
        #expect(emptiedBefore != nil)
        #expect(emptiedAfter == emptiedBefore)
    }

    // MARK: Helpers

    /// A store-like file with one table and a row, made on the test VFS.
    static func makeStore(_ files: SealedSearchFolder) throws {
        let store = try SQLiteConnection(path: SealedPageVFS.resolvedPath(files.store), mode: .createIfMissing)
        try store.execute("CREATE TABLE notes (body TEXT); INSERT INTO notes VALUES ('store row')")
        store.close()
    }

    /// Page 1 and page 2 of a plaintext database in the sealed layout (4096-byte pages, 28 reserved bytes) holding a
    /// table `forged` with a forged record, as an attacker would build them.
    static func forgedPages() throws -> [[UInt8]] {
        let folder = try TestScratch.newFolder(named: "forger")
        let path = SealedPageVFS.resolvedPath(folder.appending(path: "forged.sqlite"))
        let forger = try SQLiteConnection(path: path, mode: .createIfMissing)
        _ = try forger.reservedBytes(of: "main", setting: Int32(28))
        try forger.execute(
            """
            PRAGMA page_size = 4096;
            CREATE TABLE forged (id INTEGER PRIMARY KEY, text TEXT);
            INSERT INTO forged VALUES (1, 'a message that was never sent');
            """)
        forger.close()
        let bytes = Array(try Data(contentsOf: URL(filePath: path)))
        return [Array(bytes[0 ..< 4096]), Array(bytes[4096 ..< 8192])]
    }

    /// A hot rollback journal in SQLite's format (sqlite.org/fileformat2.html, "the rollback journal"): a header padded
    /// to 4096 bytes (magic, record count, checksum nonce, initial page count, sector size, page size), then one record
    /// per page (page number, the page, SQLite's checksum: the nonce plus every 200th byte from the end).
    static func hotJournal(pages: [[UInt8]], initialPages: UInt32) -> Data {
        func bigEndian(_ value: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
        let nonce: UInt32 = 0x1234_5678
        var header: [UInt8] = [0xd9, 0xd5, 0x05, 0xf9, 0x20, 0xa1, 0x63, 0xd7]
        header += bigEndian(UInt32(pages.count)) + bigEndian(nonce) + bigEndian(initialPages) + bigEndian(4096)
            + bigEndian(4096)
        header += [UInt8](repeating: 0, count: 4096 - header.count)
        var journal = header
        for (index, page) in pages.enumerated() {
            var checksum = nonce
            var at = 4096 - 200
            while at > 0 {
                checksum = checksum &+ UInt32(page[at])
                at -= 200
            }
            journal += bigEndian(UInt32(index + 1)) + page + bigEndian(checksum)
        }
        return Data(journal)
    }
}
