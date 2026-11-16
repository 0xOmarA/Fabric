import CryptoKit
import FabricSQLite
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Synchronization
import Testing

/// The search file's sealed pages under the store's power-loss model (DC 2.8.10, 2.8.9): the power is cut before every
/// counted call of an operation (every write, truncate, sync and delete) and after its last, and each instant is
/// imaged under every unsynced write lost, two seeded subsets lost and two torn sectors (`PowerLossModel`); a successor
/// opens every image through the layer.
@Suite(.scratchDirectory)
struct SealedPagePowerLossTests {
    /// The models every instant is imaged under.
    static let models: [PowerLossModel] = [
        .allUnsyncedWritesLost, .seededSubsetLost(seed: 1), .seededSubsetLost(seed: 2), .tornSector(seed: 1),
        .tornSector(seed: 2),
    ]

    /// DC 2.8.10. A transaction of 50 records and the truncating checkpoint after it, cut at every call: every image
    /// opens, passes `PRAGMA integrity_check` and FTS5's `integrity-check`, and holds exactly the 50 records before it
    /// or the 100 after. Fails on a sealed page torn into another, a checksum mask wrong after recovery, or zeros copied
    /// by a checkpoint.
    @Test func everyPowerCutLeavesTheOldOrTheNewTransaction() throws {
        // Arrange
        let files = try SealedSearchFolder.make("power")
        let world = try TestStorage.world(at: files.folder, tracking: .unsyncedWrites)
        let writer = try files.open(key: SealedKeys.key(), keepLogOnClose: true)
        try writer.execute("PRAGMA search.synchronous = FULL; PRAGMA fullfsync = 1; PRAGMA checkpoint_fullfsync = 1")
        try SealedSearchFolder.createSchema(on: writer)
        try SealedSearchFolder.insert(0 ..< 50, on: writer)
        try writer.execute("PRAGMA search.wal_checkpoint(TRUNCATE)")
        let old = Dictionary(uniqueKeysWithValues: (0 ..< 50).map { (Int64($0), SealedCorpus.text($0)) })
        let new = Dictionary(uniqueKeysWithValues: (0 ..< 100).map { (Int64($0), SealedCorpus.text($0)) })

        // Act
        let images = try Self.imagesAtEveryCall(world: world, name: "power-images") {
            try SealedSearchFolder.insert(50 ..< 100, on: writer)
            try writer.execute("PRAGMA search.wal_checkpoint(TRUNCATE)")
        }
        writer.close()
        var wrong: [String] = []
        var sawOld = false
        var sawNew = false
        for image in images {
            let copy = files.at(image)
            do {
                let connection = try copy.open(key: SealedKeys.key(), access: .write(.existingFile))
                defer { connection.close() }
                let rows = try SealedSearchFolder.records(on: connection)
                let intact = try SealedSearchFolder.integrityHolds(on: connection)
                sawOld = sawOld || rows == old
                sawNew = sawNew || rows == new
                if !intact || (rows != old && rows != new) {
                    wrong.append("\(image.lastPathComponent): \(rows.count) rows, intact \(intact)")
                }
            } catch {
                wrong.append("\(image.lastPathComponent): \(error) \(Self.describe(image))")
            }
        }

        // Assert
        #expect(images.count > 20)
        #expect(wrong.isEmpty, "\(wrong.prefix(5))")
        #expect(sawOld)
        #expect(sawNew)
    }

    /// DC 2.8.10. The search file attached to a power-safe store connection (through `ConnectionOpener`), three
    /// transactions each writing a store row and ten search records, cut at every call: each file holds a whole prefix
    /// of its own commits, the search file's never past the store's, and no super-journal is ever written. Fails on
    /// the order of the two commits or a super-journal.
    @Test func theAttachedPairNeverHasTheSearchSideAheadOfTheStore() throws {
        // Arrange
        let files = try SealedSearchFolder.make("pair")
        let world = try TestStorage.world(at: files.folder, tracking: .unsyncedWrites)
        let search = SearchFileAttachment(file: files.search, key: SealedKeys.key(), sealedBefore: 0)
        let writer = try SearchFileScratch.writer(files.store, search: search)
        try writer.execute("CREATE TABLE main.notes (id INTEGER PRIMARY KEY, body TEXT NOT NULL)")
        try SealedSearchFolder.createSchema(on: writer)
        try writer.execute("PRAGMA search.wal_checkpoint(TRUNCATE)")

        // Act
        let images = try Self.imagesAtEveryCall(world: world, name: "pair-images") {
            for commit in 0 ..< 3 {
                try writer.execute("BEGIN IMMEDIATE")
                try writer.execute("INSERT INTO main.notes (id, body) VALUES (\(commit), 'note \(commit)')")
                try SealedSearchFolder.insert(commit * 10 ..< commit * 10 + 10, on: writer, inTransaction: true)
                try writer.execute("COMMIT")
            }
        }
        writer.close()
        var wrong: [String] = []
        var pairs: Set<String> = []
        for image in images {
            let copy = files.at(image)
            do {
                let connection = try SearchFileScratch.writer(
                    copy.store, search: SearchFileAttachment(file: copy.search, key: SealedKeys.key(), sealedBefore: 0),
                    creation: .existingFile)
                defer { connection.close() }
                guard case .integer(let notes) = try SealedSearchFolder.scalar("SELECT count(*) FROM main.notes", on: connection)
                else {
                    wrong.append("\(image.lastPathComponent): no count")
                    continue
                }
                let rows = try SealedSearchFolder.records(on: connection)
                let searchCommits = rows.count / 10
                let wholePrefix = rows == Dictionary(
                    uniqueKeysWithValues: (0 ..< searchCommits * 10).map { (Int64($0), SealedCorpus.text($0)) })
                pairs.insert("\(notes)/\(searchCommits)")
                let intact = try SealedSearchFolder.integrityHolds(on: connection)
                if !wholePrefix || searchCommits > notes || !intact {
                    wrong.append("\(image.lastPathComponent): store \(notes), search \(rows.count)")
                }
            } catch {
                wrong.append("\(image.lastPathComponent): \(error) \(Self.describe(image))")
            }
        }
        let superJournals = world.ledger.events.filter { $0.role == .superJournal || $0.file.contains("-mj") }

        // Assert
        #expect(images.count > 10)
        #expect(wrong.isEmpty, "\(wrong.prefix(5))")
        #expect(pairs.contains("3/3"))
        #expect(pairs.contains("0/0"))
        #expect(superJournals.isEmpty)
    }

    /// DC 2.8.10, finding 10. The same cut at every call, for two ways SQLite can meet the layer that this build does
    /// not use by itself: every frame arriving as a header then a page (stock SQLite's order), and a cache of two pages,
    /// so a transaction that rewrites its pages after spilling them overwrites frames in place and rewrites their
    /// checksums. Every image opens to the old or the new transaction with both integrity checks passing. Fails on a
    /// header masked with the wrong nonce or a page sealed at the wrong number in either path.
    @Test(arguments: [SealedArrival.headerThenPage, SealedArrival.spillRewrites])
    func everyPowerCutLeavesTheOldOrTheNewTransactionWhateverOrderFramesArriveIn(_ arrival: SealedArrival) throws {
        // Arrange
        let files = try SealedSearchFolder.make("arrival-\(arrival)")
        let world = try TestStorage.world(at: files.folder, tracking: .unsyncedWrites)
        let writer = try files.open(key: SealedKeys.key(), keepLogOnClose: true)
        try writer.execute("PRAGMA search.synchronous = FULL; PRAGMA fullfsync = 1; PRAGMA checkpoint_fullfsync = 1")
        try SealedSearchFolder.createSchema(on: writer)
        try SealedSearchFolder.insert(0 ..< 50, on: writer)
        try writer.execute("PRAGMA search.wal_checkpoint(TRUNCATE)")
        switch arrival {
        case .headerThenPage: SealedPageVFS.splitFrameWrites(file: files.search)
        case .spillRewrites: try writer.execute("PRAGMA search.cache_size = 2")
        }
        let old = Dictionary(uniqueKeysWithValues: (0 ..< 50).map { (Int64($0), SealedCorpus.text($0)) })
        let new = Dictionary(uniqueKeysWithValues: (0 ..< 120).map { (Int64($0), $0 < 50 ? SealedCorpus.text($0) + " edited" : SealedCorpus.text($0)) })

        // Act
        let images = try Self.imagesAtEveryCall(world: world, name: "arrival-images-\(arrival)") {
            try writer.execute("BEGIN IMMEDIATE")
            try SealedSearchFolder.insert(50 ..< 120, on: writer, inTransaction: true)
            try writer.execute("UPDATE search.records SET text = text || ' edited' WHERE id < 50")
            try writer.execute("COMMIT")
        }
        let work = SealedPageVFS.work(file: files.search) ?? SealedPageWork()
        writer.close()
        var wrong: [String] = []
        var sawNew = false
        for image in images {
            let copy = files.at(image)
            do {
                let connection = try copy.open(key: SealedKeys.key(), access: .write(.existingFile))
                defer { connection.close() }
                let rows = try SealedSearchFolder.records(on: connection)
                let intact = try SealedSearchFolder.integrityHolds(on: connection)
                sawNew = sawNew || rows == new
                if !intact || (rows != old && rows != new) {
                    wrong.append("\(image.lastPathComponent): \(rows.count) rows, intact \(intact)")
                }
            } catch {
                wrong.append("\(image.lastPathComponent): \(error) \(Self.describe(image))")
            }
        }

        // Assert
        #expect(images.count > 10)
        #expect(wrong.isEmpty, "\(wrong.prefix(5))")
        #expect(sawNew)
        #expect(work.refusedWrites == 0)
    }

    /// DC 2.8.9, finding 5. The key change cut at every call, the rename and the folder sync included: in every image
    /// `settle` finds the file under exactly one key, the newest complete one, and under it the file holds every record
    /// and passes both integrity checks; after the change it is the new key. Fails on a window in which the file is
    /// under no key or two, or a lost rename that leaves the complete new file unused.
    @Test func aKeyChangeCutAnywhereLeavesTheFileWhollyUnderOneKey() throws {
        // Arrange
        let files = try SealedSearchFolder.make("rekey")
        let world = try TestStorage.world(at: files.folder, tracking: .unsyncedWrites)
        let current = SealedKeys.key(generation: 1)
        let next = SealedKeys.key(account: 9, generation: 2)
        let source = try files.open(key: current)
        try source.execute("PRAGMA search.synchronous = FULL; PRAGMA fullfsync = 1; PRAGMA checkpoint_fullfsync = 1")
        try SealedSearchFolder.createSchema(on: source)
        try SealedSearchFolder.insert(0 ..< 100, on: source)
        try source.execute("PRAGMA search.wal_checkpoint(TRUNCATE)")
        let nextFile = files.folder.appending(path: "search.sqlite.next")
        let expected = Dictionary(uniqueKeysWithValues: (0 ..< 100).map { (Int64($0), SealedCorpus.text($0)) })

        // Act
        let images = try Self.imagesAtEveryCall(world: world, name: "rekey-images") {
            try SearchFileKeyChange.build(from: source, next: nextFile, key: next)
            try source.execute("DETACH search")
            source.close()
            SealedPageVFS.forget(file: files.search)
            try SearchFileKeyChange.swap(next: nextFile, into: files.search)
        }
        let renames = world.ledger.events.filter { if case .rename = $0.operation { true } else { false } }
        var wrong: [String] = []
        var generations: Set<UInt32> = []
        for image in images {
            let copy = files.at(image)
            do {
                let settled = try SearchFileKeyChange.settle(
                    current: copy.search, next: copy.folder.appending(path: "search.sqlite.next"), candidates: [current, next])
                guard case .file(let key) = settled else {
                    wrong.append("\(image.lastPathComponent): undecided \(Self.describe(image))")
                    continue
                }
                generations.insert(key.generation)
                let connection = try copy.open(key: key, access: .write(.existingFile))
                defer { connection.close() }
                let rows = try SealedSearchFolder.records(on: connection)
                let intact = try SealedSearchFolder.integrityHolds(on: connection)
                if rows != expected || !intact {
                    wrong.append("\(image.lastPathComponent): \(rows.count) rows under generation \(key.generation)")
                }
            } catch {
                wrong.append("\(image.lastPathComponent): \(error) \(Self.describe(image))")
            }
        }
        let after = SearchFileKeyChange.key(of: files.search, among: [current, next])?.generation

        // Assert
        #expect(renames.count == 1)
        #expect(images.count > 5)
        #expect(wrong.isEmpty, "\(wrong.prefix(5))")
        #expect(generations == [1, 2])
        #expect(after == 2)
        #expect(!FileManager.default.fileExists(atPath: nextFile.path(percentEncoded: false)))
    }

    /// DC 2.8.9 step 3, finding 5. While another connection has the search file open, the key change's exclusive
    /// lock fails and nothing is built; once it closed, the change goes through. Fails on a key change that proceeds
    /// beside another connection.
    @Test func aKeyChangeIsRefusedWhileAnotherConnectionHoldsTheFile() throws {
        // Arrange
        let files = try SealedPageLayerTestsFiles.closed("rekey-held", key: SealedKeys.key())
        let source = try files.open(key: SealedKeys.key(), access: .write(.existingFile))
        let other = try files.open(key: SealedKeys.key(), access: .read)
        _ = try SealedSearchFolder.records(on: other)
        let nextFile = files.folder.appending(path: "search.sqlite.next")

        // Act
        var refused = false
        do {
            try SearchFileKeyChange.build(from: source, next: nextFile, key: SealedKeys.key(generation: 2))
        } catch {
            refused = true
        }
        let builtWhileHeld = FileManager.default.fileExists(atPath: nextFile.path(percentEncoded: false))
        other.close()
        try SearchFileKeyChange.build(from: source, next: nextFile, key: SealedKeys.key(generation: 2))
        let builtAfter = SearchFileKeyChange.key(of: nextFile, among: [SealedKeys.key(generation: 2)]) != nil
        source.close()

        // Assert
        #expect(refused)
        #expect(!builtWhileHeld)
        #expect(builtAfter)
    }

    // MARK: Helpers

    /// The files of an image with their sizes, for a failure's message.
    static func describe(_ image: URL) -> String {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: image.path(percentEncoded: false))) ?? []
        return names.sorted().map { name in
            let size = (try? FileManager.default.attributesOfItem(atPath: image.appending(path: name).path(percentEncoded: false))[.size] as? Int) ?? -1
            return "\(name)=\(size)"
        }.joined(separator: " ")
    }

    /// Images of the world's root before every counted call `operation` makes and after its last, under each model,
    /// in fresh folders; images with equal bytes are kept once.
    static func imagesAtEveryCall(world: SQLiteTestWorld, name: String, operation: () throws -> Void) throws -> [URL] {
        let root = try TestScratch.newFolder(named: name)
        let collected = ImageCollector(root: root)
        let first = (world.ledger.events.last?.ordinal.value ?? 0) + 1
        let ordinals = Set((first ..< first + 50_000).compactMap(SQLiteIOOrdinal.init))
        world.observe(ordinals) { _, instant in collected.image(instant) }
        defer { world.observe([]) { _, _ in } }
        try operation()
        world.snapshot { instant in collected.image(instant) }
        return collected.unique()
    }
}

/// How frames reach the layer in a power-loss run.
enum SealedArrival: String, Sendable, CustomStringConvertible {
    /// Each whole frame handed on as a header then a page.
    case headerThenPage
    /// A two-page cache, so pages are spilled and rewritten in place.
    case spillRewrites

    /// The name.
    var description: String { rawValue }
}

/// The images a power-cut run collects, made on the cutting thread under the world's lock.
final class ImageCollector: Sendable {
    /// Where images go.
    let root: URL
    /// The images made, in order.
    private let images = Mutex<[URL]>([])

    /// A collector writing under `root`.
    init(root: URL) {
        self.root = root
    }

    /// Images `instant` as a process kill leaves it (every returned write kept), then under every power-loss model
    /// whose outcome differs from the ones already imaged at this instant.
    func image(_ instant: SQLiteWorldInstant) {
        let killed = images.withLock { images -> URL in
            let url = root.appending(path: "image-\(images.count)")
            images.append(url)
            return url
        }
        try? instant.clone(into: killed)
        var outcomes: Set<PowerLossOutcome> = []
        for model in SealedPagePowerLossTests.models where outcomes.insert(instant.outcome(of: model)).inserted {
            let destination = images.withLock { images -> URL in
                let url = root.appending(path: "image-\(images.count)")
                images.append(url)
                return url
            }
            try? instant.image(model, into: destination)
        }
    }

    /// The images made, one of each set of equal bytes.
    func unique() -> [URL] {
        var seen: Set<[UInt8]> = []
        return images.withLock { $0 }.filter { image in
            let manager = FileManager.default
            guard let names = try? manager.contentsOfDirectory(atPath: image.path(percentEncoded: false)) else {
                return false
            }
            var hash = SHA256()
            for name in names.sorted() {
                hash.update(data: Data(name.utf8))
                hash.update(data: (try? Data(contentsOf: image.appending(path: name))) ?? Data())
            }
            return seen.insert(Array(hash.finalize())).inserted
        }
    }
}
