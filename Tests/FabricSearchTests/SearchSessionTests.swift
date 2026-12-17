import FabricCore
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Testing

@Suite(.serialized, .scratchDirectory)
struct SearchSessionTests {
    /// SEARCH-05: once a newer query of a view started, an older sequence is answered `.superseded` and never
    /// runs; the newer one returns its page.
    @Test func staleQuerySequenceDiscarded() async throws {
        let store = try await SearchStore.make()
        try await store.store([TestEvent.text("a", "fresh results", at: 1_000)], in: TestIDs.room("r"))
        let session = SearchSession(readers: store.readers, plaintext: store.plaintext)

        let newer = try await session.firstPage(SearchQuery(text: UserText("fresh"), scope: .account, sequence: 9))
        let older = try await session.firstPage(SearchQuery(text: UserText("fresh"), scope: .account, sequence: 8))

        guard case .page(let page) = newer else {
            Issue.record("the newest query was superseded")
            return
        }
        #expect(page.hits.map(\.event) == [TestIDs.event("a")])
        guard case .superseded = older else {
            Issue.record("an older sequence ran")
            return
        }
        await store.close()
    }
}
