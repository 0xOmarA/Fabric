import FabricCore
import FabricSearch
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// Result order is message time whatever order history arrived in (DC 14.3 document key, attack
/// R2-PERFORMANCE-04).
@Suite(.serialized, .scratchDirectory)
struct SearchOrderTests {
    /// A room's live messages of 2024 arrive first, then back-fill pages of 50 walk back to 2016, then server-search
    /// islands (every 31st message) land shuffled at scattered times, then a range of 20 messages of 2019 is evicted in
    /// one transaction and paginated again; after the job drains, the first page equals the brute-force oracle's 30
    /// newest matches by message time, and paging through every page (about 200 matches, seven pages, so the paging
    /// crosses page boundaries in every arrival region) yields exactly the oracle's full order. Weaker oracle: the corpus is generated here (substring
    /// matching over the plaintext the test wrote); the sync and pagination writers that store these events in
    /// production are DC's other packages, so events are stored the way they store them.
    @Test func searchFirstPageIsNewestByMessageTimeAfterBackfill() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let room = TestIDs.room("history")
        let start2016: Int64 = 1_451_606_400_000
        let span: Int64 = 1_717_200_000_000 - start2016
        var generator = SplitMix64(seed: 2016)
        let corpus = (0..<400).map { index -> TestEvent in
            let timestamp = start2016 + span * Int64(index) / 400 + Int64.random(in: 0..<1_000, using: &generator)
            let body = Bool.random(using: &generator) ? "status report \(index)" : "unrelated chatter \(index)"
            return TestEvent.text("e\(index)", body, at: timestamp)
        }
        let live = Array(corpus[340...])
        let backfill = stride(from: 340, to: 0, by: -50).map { Array(corpus[max(0, $0 - 50)..<$0]) }
        let islands = corpus.indices.filter { $0 % 31 == 0 }.map { corpus[$0] }
        let evicted = Array(corpus[145..<165])
        try await store.store(live, in: room, perTransaction: 50)
        for page in backfill {
            try await store.store(page.filter { !islands.map(\.id).contains($0.id) }, in: room)
        }
        try await store.store(islands.shuffled(using: &generator), in: room)
        try await store.evict(evicted, in: room)
        try await store.store(evicted, in: room)
        _ = try await store.drain()
        let oracle = corpus.filter { BruteForce.contains($0.body, "status report") }.sorted { $0.timestamp > $1.timestamp }.map(\.id)

        // Act
        let first = try await store.search("status report")
        let all = try await store.searchAll("status report")

        // Assert
        #expect(first.hits.map(\.event) == Array(oracle.prefix(30)))
        #expect(all.map(\.event) == oracle)
        #expect(first.coverage[room]?.indexing == 0)
        await store.close()
    }
}

extension TestEvent {
    /// The `body` the event was built with (text messages only).
    var body: String {
        guard let object = try? JSONSerialization.jsonObject(with: Data(raw)) as? [String: Any],
            let content = object["content"] as? [String: Any], let body = content["body"] as? String
        else {
            return ""
        }
        return body
    }
}

/// Brute-force oracles of generated corpora.
enum BruteForce {
    /// Case-insensitive containment of plain ASCII text.
    static func contains(_ text: String, _ term: String) -> Bool {
        text.lowercased().contains(term.lowercased())
    }
}
