import FabricCore
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Fabric never removes a message from this Mac by itself (owner 2026-11-23: "messages should not be pruned. Pruning
/// them would break search"): the compaction job the runtime registers, however far the store is past any budget and
/// however long its conversations have gone unopened, keeps every message, its search entry and its timeline place.
@Suite(.scratchDirectory)
struct NothingIsRemovedTests {
    /// The plain conversation's messages.
    static let plainMessages = 60

    /// Two conversations never opened (so unopened for far more than 30 days), one of them encrypted-marked, 60 messages
    /// each in sync batches, the account read to the newest, the store far past a one-byte budget, and the homeserver's
    /// clock a year after the messages; the job runs to its end. Every event, search row, page boundary and timeline
    /// item is still there, and search finds a word that only the oldest message holds. Fails if the
    /// job removed anything.
    @Test func aStoreFarPastTheOldLimitKeepsEveryMessageAndSearchFindsTheOldest() async throws {
        // Arrange
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(5))
        let plain = try RoomId("!plain:example.org")
        let secret = try RoomId("!secret:example.org")
        for room in [plain, secret] {
            try await store.join(room)
        }
        try await store.markEncrypted(secret)
        var oldest: [TestEvent] = [TestEvent.message("$p0", body: "zanzibar first words", at: 1_600_000_000_000)]
        oldest += (1..<Self.plainMessages).map { TestEvent.message("$p\($0)", body: "plain word\($0)", at: 1_600_000_000_000 + Int64($0)) }
        try await store.syncBatches(oldest, prefix: "p", in: plain)
        try await store.history(60, prefix: "s", in: secret)
        try await store.read(upTo: try EventId("$p\(Self.plainMessages - 1)"), in: plain)
        try await store.endGapWork()
        let before = (
            events: try await store.count(.events), search: try await store.count(.searchRows), boundaries: try await store.count(.boundaries),
            plain: try await store.main(of: plain), secret: try await store.main(of: secret))

        // Act
        let outcomes = try await store.drain(store.job(policy: CompactionStore.policy(budget: 1), now: ServerInstant(milliseconds: 1_640_000_000_000)))
        let after = (
            events: try await store.count(.events), search: try await store.count(.searchRows), boundaries: try await store.count(.boundaries),
            plain: try await store.main(of: plain), secret: try await store.main(of: secret))
        let session = SearchSession(readers: store.readers, damage: IgnoredSearchDamage())
        let found = try await session.firstPage(SearchQuery(text: UserText("zanzibar"), scope: .account, sequence: 1))

        // Assert
        #expect(!outcomes.isEmpty)
        #expect(after.events == before.events)
        #expect(after.search == before.search)
        #expect(after.boundaries == before.boundaries)
        #expect(after.plain == before.plain && after.secret == before.secret)
        #expect(after.plain.filter { $0.kind == 1 }.count == Self.plainMessages && after.secret.filter { $0.kind == 1 }.count == 60)
        #expect(found.hitCount == 1, "\(found)")
    }
}

/// A search damage sink for a test that expects none.
private struct IgnoredSearchDamage: SearchDamageSink {
    /// Nothing.
    func damaged(_ target: SearchRebuildTarget) async {}
}

extension SearchOutcome {
    /// The hits of a page; zero when superseded.
    fileprivate var hitCount: Int {
        if case .page(let page) = self {
            return page.hits.count
        }
        return 0
    }
}
