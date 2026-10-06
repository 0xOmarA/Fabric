import FabricCore
import FabricSearch
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// C95: the index lives in the account store, survives kills during indexing, detects damage to FTS5's shadow
/// pages and rebuilds locally, without network, to the same results.
@Suite(.serialized, .scratchDirectory)
struct IndexIntegrityTests {
    /// Events in the corpus.
    static let eventCount = 200_000
    /// The occurrence of `search.inIndexChunk` each of the ten children is killed at.
    static let killPoints = [3, 1, 8, 2, 13, 5, 1, 21, 4, 9]
    /// The queries compared before and after.
    static let queries = ["alpha", "bravo charlie", "delta", "echo", "\"foxtrot golf\"", "hotel", "india juliet kilo", "lima"]

    /// The corpus is stored in transactions of 500 (64 indexed inline each, the rest queued); ten child processes
    /// draining the `searchIndex` job are each killed with `SIGKILL` inside a chunk's transaction, then the parent
    /// finishes the drain: every query equals the brute-force oracle. Then a byte of FTS5's structure record (a
    /// shadow-table row of `search_fts_data`) is flipped in the closed file: a query reports `indexDamaged`, a
    /// verification run detects the damage (`SQLITE_CORRUPT_VTAB`, D15), the rebuild re-indexes from the event
    /// store, and every query returns exactly what it returned before the damage.
    @Test(.enabled(if: !SearchChild.isChild))
    func killDuringIndexingAndFlippedShadowByteRebuildToIdenticalResults() async throws {
        // Arrange
        let room = TestIDs.room("integrity")
        let corpus = Self.corpus()
        let store = try await SearchStore.make(named: "integrity")
        try await store.store(corpus, in: room, perTransaction: 500)
        let root = store.root
        await store.close()
        var children: [SearchChild] = []
        for point in Self.killPoints {
            children.append(try await SearchChild.run(root: root, crashRule: "search.inIndexChunk(\(point))=terminate"))
        }
        let resumed = try await SearchStore.open(root: root)
        _ = try await resumed.drain()
        let before = try await Self.results(of: resumed)
        let oracle = Self.oracle(corpus)
        await resumed.close()
        try await StoreSurgery.flipStructureByte(root: root)
        let damaged = try await SearchStore.open(root: root)

        // Act
        let damage = RecordingDamage()
        let failure = await Self.failure(of: damaged, damage: damage)
        try await damaged.write { txn throws(StoreFailure) in try SearchVerificationJob.scheduleRun(in: &txn) }
        let report = try await damaged.drain()
        let after = try await Self.results(of: damaged)
        let rows = try await IndexRows.read(damaged, room: room)

        // Assert
        let killed = children.map(\.wasKilled)
        #expect(killed == Array(repeating: true, count: Self.killPoints.count))
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: SearchChild.finishedMarker).path(percentEncoded: false)))
        #expect(before == oracle)
        #expect(failure == "indexDamaged")
        #expect(damage.targets == [.messageIndex])
        #expect(report.contains(SearchVerificationJob.name))
        #expect(after == before)
        #expect(rows.documents == Int64(Self.eventCount))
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

    /// Messages of three to eight words from a 12-word vocabulary, at distinct timestamps.
    static func corpus() -> [TestEvent] {
        let words = ["alpha", "bravo", "charlie", "delta", "echo", "foxtrot", "golf", "hotel", "india", "juliet", "kilo", "lima"]
        var generator = SeededGenerator(seed: 95)
        return (0..<eventCount).map { index in
            let body = (0..<Int.random(in: 3...8, using: &generator)).map { _ in words.randomElement(using: &generator) ?? "alpha" }
                .joined(separator: " ")
            return TestEvent.text("c\(index)", "\(body) \(index)", at: 1_600_000_000_000 + Int64(index) * 1_000)
        }
    }
}
