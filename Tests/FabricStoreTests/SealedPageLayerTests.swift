import CryptoKit
import FabricSQLite
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Testing

/// The search file's sealed-page layer (DC 2.8): what reaches the disk, what damage does, which files it refuses, what
/// it costs. Each test names the mistake it is there for.
@Suite(.scratchDirectory)
struct SealedPageLayerTests {
    /// `SQLITE_IOERR_DATA`: a page that does not open.
    static let ioErrorData: Int32 = 10 | (32 << 8)

    /// DC 2.8.6. After heavy writing, a checkpoint, an FTS5 rebuild, deletions and incremental compaction, and more
    /// writing left in the log, with a reader open (so the `-shm` exists), no file in the folder holds any corpus word or
    /// the start of any record text, and the search file does not begin with SQLite's header; after both connections
    /// closed, no `-wal` and no `-shm` is left (finding 3). Fails on any page, frame, journal or temporary file written in
    /// the clear (deliberate mistake 4: an unsealed page inside a larger WAL write), or a log kept after a clean close.
    @Test func noFileSQLiteMadeHoldsAnIndexedWordOrRecordText() throws {
        // Arrange
        let files = try SealedSearchFolder.make("plaintext")
        let key = SealedKeys.key()
        let writer = try files.open(key: key)
        try SealedSearchFolder.createSchema(on: writer)

        // Act
        for chunk in 0 ..< 6 {
            try SealedSearchFolder.insert(chunk * 200 ..< chunk * 200 + 200, on: writer)
        }
        try writer.execute("PRAGMA search.wal_checkpoint(PASSIVE)")
        try writer.execute("INSERT INTO search.docs (docs) VALUES ('rebuild')")
        try writer.execute("DELETE FROM search.records WHERE id % 3 = 0")
        try writer.execute("PRAGMA search.incremental_vacuum(16)")
        try writer.execute("PRAGMA search.wal_checkpoint(TRUNCATE)")
        try SealedSearchFolder.insert(1200 ..< 1400, on: writer)
        let reader = try files.open(key: key, access: .read)
        let rows = try SealedSearchFolder.records(on: reader)
        let matched = try SealedSearchFolder.matches(SealedCorpus.words[0], on: reader)
        let found = try files.plaintextFound(rows: 0 ..< 1400)
        let names = try files.files().keys.sorted()
        let header = try files.page(1).prefix(15)
        reader.close()
        writer.close()
        let left = try files.files().keys.sorted()

        // Assert
        #expect(rows.count == 1400 - 400)
        #expect(!matched.isEmpty)
        #expect(found.isEmpty, "in clear: \(found.prefix(5))")
        #expect(names.contains("search.sqlite-wal"))
        #expect(names.contains("search.sqlite-shm"))
        #expect(Array(header) != Array("SQLite format 3".utf8))
        #expect(!left.contains("search.sqlite-wal"), "\(left)")
        #expect(!left.contains("search.sqlite-shm"), "\(left)")
        #expect(!left.contains("search.sqlite-journal"))
    }

    /// DC 2.8.7. A file opened under another account's key, or under the next generation of the same key bytes, does
    /// not open: the attach fails and the layer counts the page that did not authenticate; the right key reads every
    /// row. Fails on a key or generation not bound into the seal.
    @Test func aWrongKeyOrGenerationDoesNotOpenTheFile() throws {
        // Arrange
        let files = try SealedSearchFolder.make("wrong-key")
        let writer = try files.open(key: SealedKeys.key())
        try SealedSearchFolder.createSchema(on: writer)
        try SealedSearchFolder.insert(0 ..< 50, on: writer)
        writer.close()

        // Act
        var outcomes: [String] = []
        for (name, other) in [("account", SealedKeys.key(account: 2)), ("generation", SealedKeys.key(generation: 2))] {
            do {
                let connection = try files.open(key: other, access: .write(.existingFile))
                outcomes.append("\(name): opened \(try SealedSearchFolder.records(on: connection).count) rows")
                connection.close()
            } catch {
                let failures = SealedPageVFS.work(file: files.search)?.authenticationFailures ?? 0
                outcomes.append("\(name): refused, \(failures > 0 ? "counted" : "not counted")")
            }
        }
        let right = try files.open(key: SealedKeys.key(), access: .write(.existingFile))
        let rows = try SealedSearchFolder.records(on: right)

        // Assert
        #expect(outcomes == ["account: refused, counted", "generation: refused, counted"])
        #expect(rows.count == 50)
        right.close()
    }

    /// DC 2.8.7. A search file cut at every page boundary and inside every page never reads: each copy fails to open
    /// or fails its integrity check, and none returns rows as if nothing were missing. Fails on a short read taken
    /// for an empty page.
    @Test func everyTruncationFailsLoudly() throws {
        // Arrange
        let files = try Self.closedFile("truncate", rows: 0 ..< 300)
        let pages = try files.pageCount()
        let cuts = (1 ..< pages).map { $0 * 4096 } + (0 ..< pages).map { $0 * 4096 + 1000 }

        // Act
        var opened: [Int] = []
        for (index, cut) in cuts.enumerated() {
            let copy = try files.copy("truncate-\(index)")
            let handle = try FileHandle(forWritingTo: copy.search)
            try handle.truncate(atOffset: UInt64(cut))
            try handle.close()
            if Self.readsCleanly(copy, key: SealedKeys.key()) {
                opened.append(cut)
            }
        }

        // Assert
        #expect(pages > 8)
        #expect(opened.isEmpty, "truncations that read cleanly: \(opened)")
    }

    /// DC 2.8.7. One bit flipped in each page of the search file, in turn, in its body, its nonce or its tag: every
    /// copy fails, and the layer counts the page that did not authenticate. Fails on an unauthenticated cipher.
    @Test func aBitFlippedInAnyPageFailsLoudly() throws {
        // Arrange
        let files = try Self.closedFile("flip", rows: 0 ..< 300)
        let pages = try files.pageCount()

        // Act
        var silent: [Int] = []
        for page in 1 ... pages {
            let copy = try files.copy("flip-\(page)")
            var bytes = try copy.page(page)
            let offset = [100, 2000, 4070, 4090][page % 4]
            bytes[offset] ^= 0x10
            try copy.replacePage(page, with: bytes)
            let clean = Self.readsCleanly(copy, key: SealedKeys.key())
            let counted = (SealedPageVFS.work(file: copy.search)?.authenticationFailures ?? 0) > 0
            if clean || !counted {
                silent.append(page)
            }
        }

        // Assert
        #expect(silent.isEmpty, "pages whose flipped bit was not caught by the layer: \(silent)")
    }

    /// DC 2.8.5. A page moved to another page number of the file, a page of another account's file, a page of the
    /// next generation sealed with the same key bytes, and a WAL frame's page put at its own number in the database
    /// file: each is refused by the layer as a page that does not authenticate, not left for SQLite to find corrupt.
    /// Fails on associated data without the page number (deliberate mistake 2), the generation or the role.
    @Test func aPageOutOfPlaceDoesNotAuthenticate() throws {
        // Arrange
        let files = try Self.closedFile("swap", rows: 0 ..< 300)
        let otherAccount = try Self.closedFile("swap-account", rows: 0 ..< 300, key: SealedKeys.key(account: 2))
        let nextGeneration = try Self.closedFile("swap-generation", rows: 0 ..< 300, key: SealedKeys.key(generation: 2))
        let logged = try SealedSearchFolder.make("swap-wal")
        let writer = try logged.open(key: SealedKeys.key(), keepLogOnClose: true)
        try SealedSearchFolder.createSchema(on: writer)
        try SealedSearchFolder.insert(0 ..< 300, on: writer)
        writer.close()
        let log = try Data(contentsOf: logged.folder.appending(path: "search.sqlite-wal"))
        let frameOfPage3 = try #require(Self.frames(log).first { $0.page == 3 })

        // Act
        var accepted: [String] = []
        let swaps: [(String, (SealedSearchFolder) throws -> Void)] = [
            ("page 3 at 4", { copy in
                let three = try copy.page(3)
                try copy.replacePage(3, with: try copy.page(4))
                try copy.replacePage(4, with: three)
            }),
            ("other account's page 3", { copy in try copy.replacePage(3, with: try otherAccount.page(3)) }),
            ("next generation's page 3", { copy in try copy.replacePage(3, with: try nextGeneration.page(3)) }),
            ("WAL frame's page 3", { copy in try copy.replacePage(3, with: frameOfPage3.bytes) }),
        ]
        for (index, swap) in swaps.enumerated() {
            let copy = try files.copy("swap-\(index)")
            try swap.1(copy)
            let clean = Self.readsCleanly(copy, key: SealedKeys.key())
            let counted = (SealedPageVFS.work(file: copy.search)?.authenticationFailures ?? 0) > 0
            if clean || !counted {
                accepted.append(swap.0)
            }
        }

        // Assert
        #expect(accepted.isEmpty, "not refused by the layer: \(accepted)")
    }

    /// DC 2.8.4. Every page of the database file and every WAL frame after heavy writing and a checkpoint carries a
    /// nonce of its own. Fails on a fixed or repeating nonce (deliberate mistake 1).
    @Test func everySealedPageCarriesANonceOfItsOwn() throws {
        // Arrange
        let files = try SealedSearchFolder.make("nonces")
        let writer = try files.open(key: SealedKeys.key(), keepLogOnClose: true)
        try SealedSearchFolder.createSchema(on: writer)
        for chunk in 0 ..< 4 {
            try SealedSearchFolder.insert(chunk * 100 ..< chunk * 100 + 100, on: writer)
        }
        try writer.execute("PRAGMA search.wal_checkpoint(PASSIVE)")
        try SealedSearchFolder.insert(400 ..< 500, on: writer)
        writer.close()

        // Act
        let database = try Data(contentsOf: files.search)
        let log = try Data(contentsOf: files.folder.appending(path: "search.sqlite-wal"))
        let pageNonces = stride(from: 0, to: database.count, by: 4096).map { Array(database[$0 + 4068 ..< $0 + 4080]) }
        let frameNonces = Self.frames(log).map { Array($0.bytes[4068 ..< 4080]) }
        let all = pageNonces + frameNonces

        // Assert
        #expect(pageNonces.count > 8)
        #expect(frameNonces.count > 8)
        #expect(Set(all).count == all.count)
    }

    /// DC 2.8.6, the checksum mask. For every frame of a log, SQLite's own running checksum, recomputed in this test
    /// from the WAL header and the frames' pages opened with the documented associated data, differs from the stored
    /// words, and equals them XOR `HMAC-SHA256(HKDF(page key, "fabric.search-pages.checksum-mask.v1"), nonce)[0..<8]`.
    /// Fails on a checksum left in the clear (deliberate mistake 6) or a mask built any other way.
    @Test func everyFrameChecksumIsMaskedExactlyAsDocumented() throws {
        // Arrange
        let files = try SealedSearchFolder.make("mask")
        let writer = try files.open(key: SealedKeys.key(), keepLogOnClose: true)
        try SealedSearchFolder.createSchema(on: writer)
        for commit in 0 ..< 3 {
            try SealedSearchFolder.insert(commit * 50 ..< commit * 50 + 50, on: writer)
        }
        writer.close()
        let log = Array(try Data(contentsOf: files.folder.appending(path: "search.sqlite-wal")))
        let key = SymmetricKey(data: [UInt8](repeating: 1, count: 32))
        let maskKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: key, info: Array("fabric.search-pages.checksum-mask.v1".utf8), outputByteCount: 32)

        // Act
        func word(_ bytes: [UInt8], _ at: Int) -> UInt32 { bytes[at ..< at + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) } }
        func little(_ bytes: [UInt8], _ at: Int) -> UInt32 {
            bytes[at ..< at + 4].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        }
        func sum(_ data: [UInt8], _ start: (UInt32, UInt32)) -> (UInt32, UInt32) {
            var (first, second) = start
            for at in stride(from: 0, to: data.count, by: 8) {
                first = first &+ little(data, at) &+ second
                second = second &+ little(data, at + 4) &+ first
            }
            return (first, second)
        }
        var chain = (word(log, 24), word(log, 28))
        var masked = 0
        var exact = 0
        let frames = Self.frames(Data(log))
        for (index, frame) in frames.enumerated() {
            let start = 32 + index * 4120
            let header = Array(log[start ..< start + 24])
            let associated = Array("fabric.search-pages.v1".utf8) + [0, 0, 0, 1, 2] + Array(header[0 ..< 4])
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: frame.bytes[4068 ..< 4080]), ciphertext: frame.bytes[0 ..< 4068],
                tag: frame.bytes[4080 ..< 4096])
            let page = Array(try AES.GCM.open(box, using: key, authenticating: associated)) + [UInt8](repeating: 0, count: 28)
            chain = sum(page, sum(Array(header[0 ..< 8]), chain))
            let real = [chain.0, chain.1].flatMap { value in [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
            let stored = Array(header[16 ..< 24])
            let mask = Array(HMAC<SHA256>.authenticationCode(for: Array(frame.bytes[4068 ..< 4080]), using: maskKey).prefix(8))
            if stored != real {
                masked += 1
            }
            if zip(stored, mask).map({ $0 ^ $1 }) == real {
                exact += 1
            }
        }

        // Assert
        #expect(frames.count > 5)
        #expect(masked == frames.count)
        #expect(exact == frames.count)
    }

    /// DC 2.8.7. A bit flipped in a committed WAL frame: recovery, which reads whole frames, ends the log there, so the
    /// file holds the commits before it and passes both integrity checks; and while another connection holds the log's
    /// index, a fresh connection's read of that page alone fails with `SQLITE_IOERR_DATA` and a checkpoint refuses to
    /// copy it. Fails on zeros returned for a page read alone (deliberate mistake 5), which the checkpoint would copy.
    @Test func aDamagedFrameEndsTheLogInRecoveryAndFailsALoneRead() throws {
        // Arrange
        let files = try SealedSearchFolder.make("wal-flip")
        let writer = try files.open(key: SealedKeys.key(), keepLogOnClose: true)
        try SealedSearchFolder.createSchema(on: writer)
        for commit in 0 ..< 5 {
            try SealedSearchFolder.insert(commit * 20 ..< commit * 20 + 20, on: writer)
        }
        writer.close()
        let logURL = files.folder.appending(path: "search.sqlite-wal")
        let frames = Self.frames(try Data(contentsOf: logURL))
        let ends = Array(frames.indices.filter { frames[$0].commits }.suffix(5))
        let damaged = try files.copy("wal-flip-recovery")
        try Self.flip(frame: ends[2] + 1, in: damaged.folder.appending(path: "search.sqlite-wal"))

        // Act
        let recovered = try damaged.open(key: SealedKeys.key(), access: .write(.existingFile))
        let recoveredRows = try SealedSearchFolder.records(on: recovered).count
        let recoveredIntact = try SealedSearchFolder.integrityHolds(on: recovered)
        let recoveryFailures = SealedPageVFS.work(file: damaged.search)?.authenticationFailures ?? 0
        recovered.close()

        let live = try files.copy("wal-flip-live")
        let holder = try live.open(key: SealedKeys.key(), keepLogOnClose: true)
        _ = try SealedSearchFolder.records(on: holder)
        for frame in ends[3] + 1 ... ends[4] {
            try Self.flip(frame: frame, in: live.folder.appending(path: "search.sqlite-wal"))
        }
        var loneRead: Int32?
        do {
            let fresh = try live.open(key: SealedKeys.key(), access: .write(.existingFile))
            defer { fresh.close() }
            _ = try SealedSearchFolder.records(on: fresh)
        } catch {
            loneRead = Self.code(of: error)
        }
        var checkpointRefused = false
        do {
            try holder.execute("PRAGMA search.wal_checkpoint(TRUNCATE)")
        } catch {
            checkpointRefused = true
        }

        // Assert
        #expect(ends.count == 5)
        #expect(recoveredRows == 60)
        #expect(recoveredIntact)
        #expect(recoveryFailures > 0)
        #expect(loneRead == Self.ioErrorData)
        #expect(checkpointRefused)
        holder.close()
    }

    /// DC 2.8.1, 2.8.6. The file is created with its journal in memory, so no journal file is ever opened, and leaving
    /// WAL for a rollback journal (which needs page 1 saved in a journal file) is refused. Fails on a journal of the
    /// search file reaching the disk.
    @Test func aJournalOfTheSearchFileNeverHoldsAPage() throws {
        // Arrange
        let files = try SealedSearchFolder.make("journal")
        let world = try TestStorage.world(at: files.folder)
        let writer = try files.open(key: SealedKeys.key())
        try SealedSearchFolder.createSchema(on: writer)
        try SealedSearchFolder.insert(0 ..< 50, on: writer)

        // Act
        var switched = false
        do {
            switched = try SealedSearchFolder.scalar("PRAGMA search.journal_mode = DELETE", on: writer) == .text("delete")
        } catch {
            switched = false
        }
        let journalCalls = world.ledger.events.filter { $0.file == "search.sqlite-journal" }
        let rows = try SealedSearchFolder.records(on: writer)
        let autoVacuum = try SealedSearchFolder.scalar("PRAGMA search.auto_vacuum", on: writer)

        // Assert
        #expect(!switched)
        #expect(journalCalls.isEmpty)
        #expect(autoVacuum == .integer(2))
        #expect(rows.count == 50)
        writer.close()
    }

    /// DC 2.8.6. With `temp_store = MEMORY`, a sort of 6 MB (past SQLite's 1 MB spill size), a temporary table and a
    /// large update pass: none asked for a file. With `FILE` the same sort spills to a temporary file, which the layer
    /// refuses, as it refuses `VACUUM INTO` another file; and the attach refuses a connection without `MEMORY`. Fails on
    /// a temporary file reaching the disk from a connection that holds search data.
    @Test func temporaryFilesStayInMemoryAndAreRefusedOtherwise() throws {
        // Arrange
        let files = try SealedSearchFolder.make("temporary")
        let writer = try files.open(key: SealedKeys.key())
        try SealedSearchFolder.createSchema(on: writer)
        try SealedSearchFolder.insert(0 ..< 2000, on: writer)

        // Act
        let sorted = try SealedSearchFolder.scalar(
            "SELECT count(*) FROM (SELECT text FROM search.records ORDER BY text DESC, id)", on: writer)
        try writer.execute("CREATE TEMP TABLE copied AS SELECT * FROM search.records")
        try writer.execute("BEGIN; UPDATE search.records SET text = text || ' x'; COMMIT")
        let refusedBefore = SealedPageVFS.refusedOpens
        let spillingSort = """
            WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 30000)
            SELECT count(*) FROM (SELECT randomblob(200) AS b FROM c ORDER BY b)
            """
        let inMemory = try SealedSearchFolder.scalar(spillingSort, on: writer)
        try writer.execute("PRAGMA temp_store = FILE")
        var refusals: [String] = []
        do {
            _ = try SealedSearchFolder.scalar(spillingSort, on: writer)
        } catch {
            refusals.append("sort of 6 MB")
        }
        try writer.execute("PRAGMA temp_store = MEMORY")
        let elsewhere = files.folder.appending(path: "copy.sqlite").path(percentEncoded: false)
        do {
            try writer.execute("VACUUM search INTO '\(elsewhere)'")
        } catch {
            refusals.append("VACUUM INTO")
        }
        let refusedAfter = SealedPageVFS.refusedOpens
        try SealedPageVFS.registerClear(file: files.folder.appending(path: "plain.sqlite"))
        let plain = try SQLiteConnection(
            path: SealedPageVFS.resolvedPath(files.folder.appending(path: "plain.sqlite")), mode: .createIfMissing,
            fileSystem: .sealedPages)
        var attachRefused = false
        do {
            try SearchFileAttachment(file: files.search, key: SealedKeys.key(), sealedBefore: 0)
                .attach(to: plain, access: .read)
        } catch {
            attachRefused = true
        }

        // Assert
        #expect(sorted == .integer(2000))
        #expect(inMemory == .integer(30000))
        #expect(refusals == ["sort of 6 MB", "VACUUM INTO"])
        #expect(refusedAfter >= refusedBefore + 2)
        #expect(!FileManager.default.fileExists(atPath: elsewhere))
        #expect(attachRefused)
        plain.close()
        writer.close()
    }

    /// DC 2.8.6. With the app's 256 MB `mmap_size`, the search file is still read through the layer (its pages are
    /// never mapped): every row reads back. Fails on memory-mapped reads of sealed bytes.
    @Test func memoryMappedReadsNeverReachTheSealedFile() throws {
        // Arrange
        let files = try Self.closedFile("mmap", rows: 0 ..< 500)
        let reader = try files.open(key: SealedKeys.key(), access: .write(.existingFile))
        try reader.execute("PRAGMA mmap_size = 268435456; PRAGMA search.mmap_size = 268435456")
        let before = SealedPageVFS.work(file: files.search)?.pagesOpened ?? 0

        // Act
        let rows = try SealedSearchFolder.records(on: reader)
        let intact = try SealedSearchFolder.integrityHolds(on: reader)
        let opened = (SealedPageVFS.work(file: files.search)?.pagesOpened ?? 0) - before

        // Assert
        #expect(rows.count == 500)
        #expect(rows[7, default: ""] == SealedCorpus.text(7))
        #expect(intact)
        #expect(opened > 0)
        reader.close()
    }

    /// DC 2.8.4, the lead's point a. An injected budget (a key change due at 100 sealed writes, refusal at 160): the
    /// file reports `keyChangeDue` once past 100 while writes go on; the key change it starts builds a file under the
    /// next key whose count begins again; and on a file past 160 every write is refused, the checkpoint's too, while
    /// every record still reads. Fails on a layer that passes the limit or never says a key change is due.
    @Test func theInjectedWriteLimitStartsAKeyChangeAndIsNeverPassed() throws {
        // Arrange
        let budget = SealedWriteBudget(keyChangeAt: 100, refusedAt: 160)
        let files = try SealedSearchFolder.make("budget")
        let writer = try files.open(key: SealedKeys.key(), budget: budget)
        try SealedSearchFolder.createSchema(on: writer)
        var states: [SealedWriteState] = []
        var inserted = 0
        while SealedPageVFS.writeState(file: files.search) == .withinBudget, inserted < 2000 {
            try SealedSearchFolder.insert(inserted ..< inserted + 20, on: writer)
            inserted += 20
        }
        states.append(SealedPageVFS.writeState(file: files.search) ?? .withinBudget)

        // Act
        let next = files.folder.appending(path: "search.sqlite.next")
        let nextKey = SealedKeys.key(account: 3, generation: 2)
        try SearchFileKeyChange.build(from: writer, next: next, key: nextKey)
        try writer.execute("DETACH search")
        writer.close()
        SealedPageVFS.forget(file: files.search)
        try SearchFileKeyChange.swap(next: next, into: files.search)
        let renewed = try files.open(key: nextKey, access: .write(.existingFile), budget: budget)
        let renewedRows = try SealedSearchFolder.records(on: renewed).count
        states.append(SealedPageVFS.writeState(file: files.search) ?? .exhausted)
        renewed.close()
        SealedPageVFS.forget(file: files.search)
        let spent = try files.open(key: nextKey, access: .write(.existingFile), sealedBefore: 159, budget: budget)
        var refused = false
        do {
            try SealedSearchFolder.insert(5000 ..< 5040, on: spent)
        } catch {
            refused = true
            try? spent.execute("ROLLBACK")
        }
        let readable = try SealedSearchFolder.records(on: spent).count
        let work = SealedPageVFS.work(file: files.search)
        states.append(SealedPageVFS.writeState(file: files.search) ?? .withinBudget)
        spent.close()

        // Assert
        #expect(SealedWriteBudget.standard.state(after: (1 << 31) - 1) == .withinBudget)
        #expect(SealedWriteBudget.standard.state(after: 1 << 31) == .keyChangeDue)
        #expect(SealedWriteBudget.standard.state(after: 3 << 30) == .exhausted)
        #expect(states == [.keyChangeDue, .withinBudget, .exhausted])
        #expect(renewedRows == inserted)
        #expect(refused)
        #expect(readable == inserted)
        #expect((work?.budgetRefusals ?? 0) > 0)
        #expect((work?.pagesSealed ?? 0) <= 1)
    }

    /// DC 2.8.1, finding 7. After half the records are deleted, `incremental_vacuum` in chunks of 16 pages gives the
    /// free pages back: each chunk seals at most a bounded number of pages, opens no journal or temporary file, and the
    /// file shrinks. Fails on compaction that copies the whole file. The refusals it counts are its own file's, not the
    /// process's: an unrelated refused open in the middle (another test of the process) leaves them at 0, where a
    /// process-wide count would move (the fault of 2026-11-18, job 1118-045656-3745).
    @Test func compactionIsIncrementalAndBoundedPerChunk() throws {
        // Arrange
        let files = try SealedSearchFolder.make("compact")
        let world = try TestStorage.world(at: files.folder)
        let writer = try files.open(key: SealedKeys.key())
        try SealedSearchFolder.createSchema(on: writer)
        try SealedSearchFolder.insert(0 ..< 2000, on: writer)
        try writer.execute("PRAGMA search.wal_checkpoint(TRUNCATE)")
        let pagesBefore = try files.pageCount()
        try writer.execute("DELETE FROM search.records WHERE id % 2 = 0")
        try writer.execute("PRAGMA search.wal_checkpoint(TRUNCATE)")

        // Act
        var sealedPerChunk: [Int64] = []
        while case .integer(let free) = try SealedSearchFolder.scalar("PRAGMA search.freelist_count", on: writer), free > 0,
            sealedPerChunk.count < 100
        {
            let before = SealedPageVFS.work(file: files.search)?.pagesSealed ?? 0
            try writer.execute("PRAGMA search.incremental_vacuum(16)")
            sealedPerChunk.append((SealedPageVFS.work(file: files.search)?.pagesSealed ?? 0) - before)
        }
        let elsewhere = SealedPageVFS.resolvedPath(files.folder.appending(path: "unregistered.sqlite"))
        let noise = try? SQLiteConnection(path: elsewhere, mode: .createIfMissing, fileSystem: .sealedPages)
        try writer.execute("PRAGMA search.wal_checkpoint(TRUNCATE)")
        let pagesAfter = try files.pageCount()
        let otherFiles = world.ledger.events.filter { event in
            event.file.hasPrefix("search.sqlite") && (event.role == .journal || event.role == .temporary)
        }
        let rows = try SealedSearchFolder.records(on: writer).count
        writer.close()

        // Assert
        #expect(!sealedPerChunk.isEmpty)
        #expect(sealedPerChunk.allSatisfy { $0 <= 40 }, "\(sealedPerChunk)")
        #expect(pagesAfter < pagesBefore)
        #expect(otherFiles.isEmpty)
        #expect(noise == nil)
        #expect(SealedPageVFS.work(file: files.search)?.refusedOpens == 0)
        #expect(rows == 1000)
    }

    /// DC 2.8.12, counted cost. A commit seals one page per WAL frame written and makes one write per SQLite write; a
    /// checkpoint opens each frame once and seals each page it writes once; a cold read opens one page per page read
    /// from disk with one read below; a warm re-read is served from SQLite's page cache, opening fewer pages than the
    /// cold read and still exactly one per page read below. The system SQLite's page cache may give pages back under
    /// memory pressure, so a warm re-read beside a full unit run reopened a few (12 of 90) while it opens none alone.
    /// Fails on a later change that reads or seals more per page, or that defeats the page cache.
    @Test func eachPageCostsOneSealOrOneOpen() throws {
        // Arrange
        let files = try SealedSearchFolder.make("cost")
        let world = try TestStorage.world(at: files.folder)
        let writer = try files.open(key: SealedKeys.key(), keepLogOnClose: true)
        try SealedSearchFolder.createSchema(on: writer)
        try SealedSearchFolder.insert(0 ..< 200, on: writer)
        func work() -> SealedPageWork { SealedPageVFS.work(file: files.search) ?? SealedPageWork() }
        func writes(_ file: String, since ledger: SQLiteSyncLedger) -> (calls: Int, bytes: Int) {
            let sizes = world.ledger.since(ledger).events.filter { $0.file == file }.compactMap { event -> Int? in
                if case .write(_, let bytes) = event.operation { bytes } else { nil }
            }
            return (sizes.count, sizes.reduce(0, +))
        }

        // Act
        let beforeCommit = (work(), world.ledger)
        try SealedSearchFolder.insert(200 ..< 400, on: writer)
        let commit = (work(), writes("search.sqlite-wal", since: beforeCommit.1))
        let beforeCheckpoint = (work(), world.ledger)
        try writer.execute("PRAGMA search.wal_checkpoint(TRUNCATE)")
        let checkpoint = (work(), writes("search.sqlite", since: beforeCheckpoint.1))
        let reader = try files.open(key: SealedKeys.key(), access: .read)
        let beforeCold = work()
        _ = try SealedSearchFolder.records(on: reader)
        let cold = work()
        _ = try SealedSearchFolder.records(on: reader)
        let warm = work()

        // Assert
        let framesWritten = Int64(commit.1.bytes / 4120)
        #expect(commit.1.bytes % 4120 == 32 || commit.1.bytes % 4120 == 0)
        #expect(commit.0.pagesSealed - beforeCommit.0.pagesSealed == framesWritten)
        #expect(commit.0.baseWrites - beforeCommit.0.baseWrites == Int64(commit.1.calls))
        let pagesWritten = Int64(checkpoint.1.bytes / 4096)
        #expect(pagesWritten > 0)
        #expect(checkpoint.0.pagesSealed - beforeCheckpoint.0.pagesSealed == pagesWritten)
        #expect(checkpoint.0.pagesOpened - beforeCheckpoint.0.pagesOpened == pagesWritten)
        #expect(cold.pagesOpened - beforeCold.pagesOpened > 0)
        #expect(cold.pagesOpened - beforeCold.pagesOpened == cold.baseReads - beforeCold.baseReads)
        #expect(warm.pagesOpened - cold.pagesOpened < cold.pagesOpened - beforeCold.pagesOpened)
        #expect(warm.pagesOpened - cold.pagesOpened == warm.baseReads - cold.baseReads)
        reader.close()
        writer.close()
    }

    /// DC 2.8.6, the lead's condition on the pass-through. The same workload on a store-like file, once on the test VFS
    /// and once through the layer (registered clear): the same writes, truncates, syncs and deletes at the same offsets
    /// and sizes, the same database bytes (header counters aside) and the same counted work; with the search file
    /// attached and written in the same transactions, the store file's calls are still the same. Fails on a
    /// pass-through that changes, adds or reorders anything of the store's.
    @Test func thePassThroughLeavesTheStoresFilesAndWorkUnchanged() throws {
        // Arrange
        let direct = try SealedSearchFolder.make("direct")
        let layered = try SealedSearchFolder.make("layered")
        let attached = try SealedSearchFolder.make("attached")
        let worlds = (
            try TestStorage.world(at: direct.folder), try TestStorage.world(at: layered.folder),
            try TestStorage.world(at: attached.folder)
        )
        try SealedPageVFS.registerClear(file: layered.store)

        // Act
        let plain = try Self.storeWorkload(
            SQLiteConnection(path: direct.store.path(percentEncoded: false), mode: .createIfMissing, fileSystem: .processDefault))
        let through = try Self.storeWorkload(
            SQLiteConnection(path: layered.store.path(percentEncoded: false), mode: .createIfMissing, fileSystem: .sealedPages))
        let withSearch = try attached.open(key: SealedKeys.key())
        try SealedSearchFolder.createSchema(on: withSearch)
        let alongside = try Self.storeWorkload(withSearch, search: true)
        func storeCalls(_ world: SQLiteTestWorld) -> [String] {
            world.ledger.events.filter { $0.file.hasPrefix("store-like.sqlite") }.map { "\($0.file) \($0.operation)" }
        }

        // Assert
        #expect(storeCalls(worlds.1) == storeCalls(worlds.0))
        #expect(storeCalls(worlds.2) == storeCalls(worlds.0))
        #expect(through.digest == plain.digest)
        #expect(alongside.digest == plain.digest)
        #expect(Self.statementWork(through.work) == Self.statementWork(plain.work))
        #expect(!storeCalls(worlds.0).isEmpty)
    }

    // MARK: Helpers

    /// The counted work a connection's statements decide (statements run and compiled, virtual-machine steps, full
    /// scans, sorts, automatic indexes, commits). Page requests are left out: they count lookups in SQLite's page cache,
    /// which sits above any file layer, so the sealed layer cannot change them, and they varied once between two runs of
    /// the same statements (job 1118-045656-3745: 360 against 359) for a cause not found and not reproduced in ten
    /// whole runs of FabricStoreTests. What the layer can change, the file's calls and bytes, is compared exactly.
    static func statementWork(_ work: WorkReading) -> [Int64] {
        [work.executedStatements, work.preparedStatements, work.virtualMachineSteps, work.fullScanSteps, work.sorts,
         work.autoIndexSteps, work.commits]
    }

    /// The extended SQLite code behind `error`, as the layer reported it.
    static func code(of error: any Error) -> Int32? {
        switch error {
        case let failure as SQLiteFailure: failure.extendedCode
        case StoreFailure.io(let code) as StoreFailure: code
        default: nil
        }
    }

    /// A search file of `rows` under `key`, checkpointed into its database file and closed (no log).
    static func closedFile(_ name: String, rows: Range<Int>, key: PageKey = SealedKeys.key()) throws -> SealedSearchFolder {
        let files = try SealedSearchFolder.make(name)
        let writer = try files.open(key: key)
        try SealedSearchFolder.createSchema(on: writer)
        try SealedSearchFolder.insert(rows, on: writer)
        try writer.execute("PRAGMA search.wal_checkpoint(TRUNCATE)")
        writer.close()
        return files
    }

    /// Whether `files` opens under `key` and reads every record and both integrity checks without an error.
    static func readsCleanly(_ files: SealedSearchFolder, key: PageKey) -> Bool {
        guard let connection = try? files.open(key: key, access: .write(.existingFile)) else {
            return false
        }
        defer { connection.close() }
        guard (try? SealedSearchFolder.records(on: connection)) != nil else {
            return false
        }
        return (try? SealedSearchFolder.integrityHolds(on: connection)) == true
    }

    /// One frame of a WAL file: its page number, whether it ends a commit, its sealed page.
    struct Frame {
        /// The page number.
        let page: UInt32
        /// Whether it is a commit's last frame.
        let commits: Bool
        /// The sealed page.
        let bytes: [UInt8]
    }

    /// The frames of the WAL `log` that carry its header's salts.
    static func frames(_ log: Data) -> [Frame] {
        let bytes = Array(log)
        guard bytes.count >= 32 else {
            return []
        }
        let salts = Array(bytes[16 ..< 24])
        var frames: [Frame] = []
        var start = 32
        while start + 4120 <= bytes.count, Array(bytes[start + 8 ..< start + 16]) == salts {
            let number = bytes[start ..< start + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            let size = bytes[start + 4 ..< start + 8].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            frames.append(Frame(page: number, commits: size != 0, bytes: Array(bytes[start + 24 ..< start + 4120])))
            start += 4120
        }
        return frames
    }

    /// Flips one bit in the page of frame `index` of the WAL at `url`.
    static func flip(frame index: Int, in url: URL) throws {
        var bytes = try Data(contentsOf: url)
        bytes[32 + index * 4120 + 24 + 500] ^= 0x01
        try bytes.write(to: url)
    }

    /// The pass-through comparison's workload on a store table: three commits, a truncating checkpoint, then the
    /// file's digest with the header counters zeroed and the connection's counted work.
    static func storeWorkload(_ connection: SQLiteConnection, search: Bool = false) throws -> (digest: [UInt8], work: WorkReading) {
        try connection.execute("PRAGMA temp_store = MEMORY; PRAGMA journal_mode = WAL; PRAGMA cache_size = -2048")
        try connection.execute("CREATE TABLE main.notes (id INTEGER PRIMARY KEY, body TEXT NOT NULL)")
        for commit in 0 ..< 3 {
            try connection.execute("BEGIN IMMEDIATE")
            for row in 0 ..< 100 {
                try connection.execute("INSERT INTO main.notes (body) VALUES ('note \(commit) \(row)')")
            }
            if search {
                try SealedSearchFolder.insert(commit * 10 ..< commit * 10 + 10, on: connection, inTransaction: true)
            }
            try connection.execute("COMMIT")
        }
        try connection.execute("PRAGMA main.wal_checkpoint(TRUNCATE)")
        let work = connection.work
        let path = try SealedSearchFolder.scalar("SELECT file FROM pragma_database_list WHERE name = 'main'", on: connection)
        connection.close()
        guard case .text(let file) = path else {
            return ([], work)
        }
        var bytes = Array(try Data(contentsOf: URL(filePath: file)))
        for index in [24, 25, 26, 27, 92, 93, 94, 95] {
            bytes[index] = 0
        }
        return (Array(SHA256.hash(data: bytes)), work)
    }
}
