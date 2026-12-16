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
        let session = SearchSession(readers: store.readers, damage: RecordingDamage())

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

    /// A verification run over an intact index samples every chunk, finds every sample, and rebuilds nothing.
    @Test func verificationOfAnIntactIndexChangesNothing() async throws {
        let store = try await SearchStore.make()
        try await store.store((0..<40).map { TestEvent.text("v\($0)", "verified text \($0)", at: Int64(1_000 + $0)) }, in: TestIDs.room("r"))
        try await store.write { txn throws(StoreFailure) in try SearchVerificationJob.scheduleRun(in: &txn) }
        let before = try await IndexRows.read(store, room: TestIDs.room("r"))

        let chunks = try await store.drain()
        let after = try await IndexRows.read(store, room: TestIDs.room("r"))

        #expect(chunks == Array(repeating: SearchVerificationJob.name, count: 10))
        #expect(after == before)
        await store.close()
    }
}
