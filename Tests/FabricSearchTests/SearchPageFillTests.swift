import FabricCore
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Testing

/// The page-filling clauses of the wall-clock `SearchBudgetTests` as a deterministic count check (scripts/
/// coverage-suspended.txt; DC 14.5): the account-wide first page of a common term and of a two-term query is a full
/// page, and the first page of a term in 60% of the messages, scoped to one quiet room, is a full page of that room
/// only, on a warm store and on the same store reopened.
@Suite(.scratchDirectory)
struct SearchPageFillTests {
    /// Five rooms of 60 messages, every one holding "common" and three in five "alpha": the account-wide pages of
    /// "common" and "common alpha" are full, and so is the quiet room's page of "alpha", which lists only that room and
    /// the same events once the store is opened again.
    @Test func firstPagesAreFullAccountWideAndScopedToTheQuietRoomWarmAndReopened() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let busy = (0..<4).map { TestIDs.room("busy\($0)") }
        let quiet = TestIDs.room("quiet")
        for (index, room) in (busy + [quiet]).enumerated() {
            let events = (0..<60).map { number in
                TestEvent.text("r\(index)m\(number)", number % 5 < 3 ? "common alpha \(number)" : "common \(number)", at: Int64(1_000 * index + number))
            }
            try await store.store(events, in: room, perTransaction: 60)
        }
        _ = try await store.drain()
        let quietScope = SearchScope.rooms(SearchRooms(single: quiet))

        // Act
        let common = try await store.search("common")
        let twoTerms = try await store.search("common alpha")
        let warm = try await store.search("alpha", scope: quietScope)
        await store.close()
        let reopened = try await SearchStore.open(root: store.root)
        let cold = try await reopened.search("alpha", scope: quietScope)
        await reopened.close()

        // Assert
        #expect(common.hits.count == SearchSession.pageSize)
        #expect(twoTerms.hits.count == SearchSession.pageSize)
        #expect(warm.hits.count == SearchSession.pageSize)
        #expect(warm.hits.allSatisfy { $0.room == quiet })
        #expect(cold.hits.map(\.event) == warm.hits.map(\.event))
    }
}
