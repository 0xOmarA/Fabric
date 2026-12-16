import FabricCore
import FabricSearch
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// C95: the index lives in the account store, survives crashes during indexing, detects damage to FTS5's shadow
/// pages and rebuilds locally, without network, to the same results.
@Suite(.scratchDirectory)
struct IndexIntegrityTests {
    /// The queries compared with the brute-force oracle.
    static let queries = ["alpha", "bravo charlie", "delta", "echo", "\"foxtrot golf\"", "hotel", "india juliet kilo", "lima"]

    /// The seeded corpus of the indexing crash cases, built once per test process and cloned by every case.
    static let seeded = ProcessOnce { try await IndexingSeed.build() }

    /// One case of the indexing crash matrix: 300 messages stored in three transactions of 100 (64 indexed inline each,
    /// the other 108 queued for the `searchIndex` job, here composed with chunks of 20: six chunks), seeded once per
    /// process. A crash world over a clone of the seed drains the search jobs and kills its owner in chunk `k` before its commit
    /// (`search.inIndexChunk(k)`) or right after chunk `k`'s commit (`store.afterCommit`); the cases cover both for
    /// every chunk of the back-fill. The next owner finds exactly the documents of the chunks committed before the
    /// death, the rest still queued and the room's coverage counting both; after its drain every query returns exactly
    /// what the brute-force oracle over the bodies returns, with every message indexed and nothing queued.
    @Test(arguments: IndexingCrash.all)
    func searchIndexingHaltedAtEveryChunkMatchesTheOracle(_ crash: IndexingCrash) async throws {
        // Arrange
        let seed = try await Self.seeded.value()
        let world = try CrashWorld(root: try seed.clone(into: TestScratch.newFolder(named: "world")))

        // Act
        let killed = try await world.run(rules: [crash.rule]) { process async throws in
            let store = try await SearchStore.open(root: process.incarnation.root, checkpoints: .manual)
            process.onEnd { await store.close() }
            _ = try await store.drain(chunk: IndexingSeed.chunk)
        }
        let recovered = try await world.run { process async throws -> IndexingRecovery in
            let store = try await SearchStore.open(root: process.incarnation.root, checkpoints: .manual)
            process.onEnd { await store.close() }
            let left = try await IndexRows.read(store, room: IndexingSeed.room)
            _ = try await store.drain(chunk: IndexingSeed.chunk)
            return IndexingRecovery(
                left: left, results: try await Self.results(of: store), drained: try await IndexRows.read(store, room: IndexingSeed.room))
        }

        // Assert
        let recovery = try recovered.outcome.get()
        #expect(seed.rows(afterChunks: IndexingCrash.chunks - 1).pending != [:])
        #expect(seed.rows(afterChunks: IndexingCrash.chunks).pending == [:])
        #expect(killed.end.text == crash.boundary)
        #expect(recovered.end == .survived)
        #expect(recovery.left == seed.rows(afterChunks: crash.committedBeforeDeath))
        #expect(recovery.results == seed.oracle)
        #expect(recovery.drained.documents == Int64(IndexingSeed.eventCount))
        #expect(recovery.drained.pending.isEmpty)
    }

    /// 300 messages stored in transactions of 100 and drained; then a byte of FTS5's structure record (a shadow-table
    /// row of `search_fts_data`) is flipped in the closed store: a query reports `indexDamaged` and the message index
    /// as the damaged target, a verification run detects the damage (`SQLITE_CORRUPT_VTAB`, D15), the rebuild
    /// re-indexes from the event store, and every query returns exactly what it returned before the damage, which is
    /// the brute-force oracle's answer, with every message indexed and nothing queued.
    @Test func flippedStructureByteIsDetectedAndRebuiltToIdenticalResults() async throws {
        // Arrange
        let corpus = IndexingSeed.corpus(count: 300)
        let store = try await SearchStore.make(named: "integrity")
        try await store.store(corpus, in: IndexingSeed.room, perTransaction: 100)
        _ = try await store.drain()
        let before = try await Self.results(of: store)
        await store.close()
        try await StoreSurgery.flipStructureByte(root: store.root)
        let damaged = try await SearchStore.open(root: store.root)

        // Act
        let damage = RecordingDamage()
        let failure = await Self.failure(of: damaged, damage: damage)
        try await damaged.write { txn throws(StoreFailure) in try SearchVerificationJob.scheduleRun(in: &txn) }
        let report = try await damaged.drain()
        let after = try await Self.results(of: damaged)
        let rows = try await IndexRows.read(damaged, room: IndexingSeed.room)

        // Assert
        #expect(before == Self.oracle(corpus))
        #expect(failure == "indexDamaged")
        #expect(damage.targets == [.messageIndex])
        #expect(report.contains(SearchVerificationJob.name))
        #expect(after == before)
        #expect(rows.documents == 300)
        #expect(rows.pending.isEmpty)
        await damaged.close()
    }

    /// Every query's hits, as event IDs in result order.
    static func results(of store: SearchStore) async throws -> [String: [EventId]] {
        var results: [String: [EventId]] = [:]
        for query in queries {
            results[query] = try await store.searchAll(query).map(\.event)
        }
        return results
    }

    /// The brute-force answer: events whose body holds every term, newest first.
    static func oracle(_ corpus: [TestEvent]) -> [String: [EventId]] {
        var results: [String: [EventId]] = [:]
        for query in queries {
            let terms = query.contains("\"") ? [query.replacing("\"", with: "")] : query.split(separator: " ").map(String.init)
            results[query] = corpus.filter { event in terms.allSatisfy { BruteForce.contains(event.body, $0) } }
                .sorted { $0.timestamp > $1.timestamp }.map(\.id)
        }
        return results
    }

    /// The first query's failure, as a name.
    static func failure(of store: SearchStore, damage: RecordingDamage) async -> String {
        let session = SearchSession(readers: store.readers, damage: damage)
        do throws(SearchFailure) {
            _ = try await session.firstPage(SearchQuery(text: UserText("alpha"), scope: .account, sequence: 1))
            return "none"
        } catch .indexDamaged {
            return "indexDamaged"
        } catch {
            return "\(error)"
        }
    }
}

/// Where one indexing case kills the owner.
struct IndexingCrash: Sendable, CustomTestStringConvertible {
    /// The back-fill's chunks: 300 messages less three transactions' 64 inline ones, 20 a chunk.
    static let chunks = 6

    /// Both deaths at every chunk of the back-fill.
    static let all = (0..<chunks).flatMap { [IndexingCrash(chunk: $0, death: .beforeCommit), IndexingCrash(chunk: $0, death: .afterCommit)] }

    /// The chunk, counting from 0.
    let chunk: Int
    /// Before or after its commit.
    let death: IndexingDeath

    /// The scope rule that kills there: the job's own point for the chunk, or the chunk's commit, the drain's
    /// `chunk + 1`-th.
    var rule: CrashScopeRule {
        switch death {
        case .beforeCommit: CrashScopeRule(name: "search.inIndexChunk", match: .index(chunk), action: .halt)
        case .afterCommit: CrashScopeRule(name: "store.afterCommit", match: .occurrence(chunk + 1), action: .halt)
        }
    }

    /// The boundary the owner dies at, as a crash world names it.
    var boundary: String {
        switch death {
        case .beforeCommit: "search.inIndexChunk(\(chunk))#\(chunk + 1)"
        case .afterCommit: "store.afterCommit#\(chunk + 1)"
        }
    }

    /// The chunks in the store when the owner died.
    var committedBeforeDeath: Int {
        switch death {
        case .beforeCommit: chunk
        case .afterCommit: chunk + 1
        }
    }

    /// The case as the test run names it.
    var testDescription: String {
        "chunk \(chunk) \(death)"
    }
}

/// Whether an owner dies before or after a chunk's commit.
enum IndexingDeath: Sendable, CustomStringConvertible {
    /// Inside the chunk's transaction, before `COMMIT`.
    case beforeCommit
    /// Right after `COMMIT`.
    case afterCommit

    /// The death as a case names it.
    var description: String {
        switch self {
        case .beforeCommit: "before its commit"
        case .afterCommit: "after its commit"
        }
    }
}

/// The seeded corpus of the indexing crash cases and what an uninterrupted back-fill of it does.
struct IndexingSeed: Sendable {
    /// The room of the corpus.
    static let room = TestIDs.room("integrity")
    /// Messages in the corpus.
    static let eventCount = 300
    /// Messages stored in one transaction.
    static let perTransaction = 100
    /// The back-fill's chunk: small, so a small corpus still splits into several chunks.
    static let chunk = SearchIndexChunk(documents: 20)

    /// The closed seeded store's folder, in the process's scratch folder; never opened after seeding.
    let folder: URL
    /// The rows right after seeding.
    let seeded: IndexRows
    /// The brute-force answer of every query over the corpus.
    let oracle: [String: [EventId]]

    /// The rows after `count` back-fill chunks: that many chunks' documents indexed, the rest still queued under the
    /// same reason, and the room's coverage counting both.
    func rows(afterChunks count: Int) -> IndexRows {
        let indexed = min(Int64(count) * Int64(Self.chunk.documents), seeded.pending.values.reduce(0, +))
        let pending = seeded.pending.compactMapValues { queued in queued - indexed > 0 ? queued - indexed : nil }
        let coverage = seeded.coverage.map { row in
            CoverageRow(
                indexed: row.indexed + indexed, pending: row.pending - indexed, undecryptable: row.undecryptable, unindexable: row.unindexable,
                reach: row.reach)
        }
        return IndexRows(documents: seeded.documents + indexed, pending: pending, coverage: coverage)
    }

    /// A copy-on-write clone of the seeded store in `folder`, which the world then owns.
    func clone(into folder: URL) throws -> URL {
        let root = folder.appending(path: "store", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: self.folder, to: root)
        return root
    }

    /// Stores the corpus in a store in the process's scratch folder in transactions of 100.
    static func build() async throws -> IndexingSeed {
        let seed = try TestScratch.processFolder().appending(path: "indexing-crash-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: seed, withIntermediateDirectories: true)
        let corpus = corpus(count: eventCount)
        let location = StoreLocation(root: FabricPaths(root: seed), account: try AccountKey("0123456789abcdef0123456789abcdef"))
        _ = try await StoreTemplates.createAccountStore(location, modules: try SearchStore.modules(), creator: .app)
        let store = try await SearchStore.open(root: seed)
        try await store.store(corpus, in: room, perTransaction: perTransaction)
        let seeded = try await IndexRows.read(store, room: room)
        await store.close()
        return IndexingSeed(folder: seed, seeded: seeded, oracle: IndexIntegrityTests.oracle(corpus))
    }

    /// Messages of three to eight words from a 12-word vocabulary, at distinct timestamps.
    static func corpus(count: Int) -> [TestEvent] {
        let words = ["alpha", "bravo", "charlie", "delta", "echo", "foxtrot", "golf", "hotel", "india", "juliet", "kilo", "lima"]
        var generator = SplitMix64(seed: 95)
        return (0..<count).map { index in
            let body = (0..<Int.random(in: 3...8, using: &generator)).map { _ in words.randomElement(using: &generator) ?? "alpha" }
                .joined(separator: " ")
            return TestEvent.text("c\(index)", "\(body) \(index)", at: 1_600_000_000_000 + Int64(index) * 1_000)
        }
    }
}

/// What the next owner found and made of the store.
struct IndexingRecovery: Sendable {
    /// The rows as the dead owner left them.
    let left: IndexRows
    /// Every query's hits after the next owner's drain.
    let results: [String: [EventId]]
    /// The rows after that drain.
    let drained: IndexRows
}

extension CrashRunEnd {
    /// The boundary a killed incarnation died at (`name#k`), or `survived`.
    var text: String {
        switch self {
        case .survived: "survived"
        case .killed(let boundary): boundary.text
        }
    }
}
