import FabricCore
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Synchronization
import Testing

/// Query sequencing, server-search merging and paging, and verification runs (DC 14.5, 14.8, 14.9).
@Suite(.serialized, .scratchDirectory)
struct SearchSessionTests {
    /// SEARCH-05: once a newer query of a view started, an older sequence is answered `.superseded` and never
    /// runs; the newer one returns its page.
    @Test func staleQuerySequenceDiscarded() async throws {
        // Arrange
        let store = try await SearchStore.make()
        try await store.store([TestEvent.text("a", "fresh results", at: 1_000)], in: TestIDs.room("r"))
        let session = SearchSession(readers: store.readers, damage: RecordingDamage())

        // Act
        let newer = try await session.firstPage(SearchQuery(text: UserText("fresh"), scope: .account, sequence: 9))
        let older = try await session.firstPage(SearchQuery(text: UserText("fresh"), scope: .account, sequence: 8))

        // Assert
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

    /// DC 14.1, 14.9 (unit form; the tuwunel form is in FabricIntegrationTests): local hits and a stored server page's
    /// hits are merged by event ID, a result found by both is listed once, with the server's highlights, and labelled
    /// `.both`, a result only the server matched (by its own token rules) is listed and labelled `.server`, and the merged
    /// list is newest first by message time.
    @Test func mergeLabelsBothSourcesAndKeepsMessageTimeOrder() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let room = TestIDs.room("r")
        try await store.store(
            [TestEvent.text("new", "report", at: 9_000), TestEvent.text("mid", "report", at: 5_000), TestEvent.text("old", "reporting", at: 1_000)],
            in: room)
        let local = try await store.search("report").hits.filter { $0.event != TestIDs.event("old") }
        let page = ServerSearchPage(
            results: [
                ServerSearchResult(event: TestIDs.event("mid"), room: room, originServerTimestamp: 5_000),
                ServerSearchResult(event: TestIDs.event("old"), room: room, originServerTimestamp: 1_000),
            ],
            highlights: [UserText("reporting")], receiveLimit: SearchStore.receiveLimit, continuation: .end)
        let server = try await ServerSearchHitReader(readers: store.readers, plaintext: store.plaintext).hits(of: page)

        // Act
        let merged = SearchMerge.merge(local: local, server: server)
        let labels = SearchMerge.labels(of: server, against: local)

        // Assert
        #expect(merged.map(\.event) == ["new", "mid", "old"].map(TestIDs.event))
        #expect(merged.map(\.emphasis) == [.queryTerms, .serverHighlights([UserText("reporting")]), .serverHighlights([UserText("reporting")])])
        #expect(labels == [TestIDs.event("mid"): .both, TestIDs.event("old"): .server])
        await store.close()
    }

    /// DC 14.5 "Order", 14.9 (the interim order of the search brief's O1): merging keeps the local order, whole-word
    /// hits before word-beginning hits even when a word-beginning hit is newer; a hit both sides found keeps its local
    /// place with the server's highlights; a hit only the server's own matching found (here "misreport", which the local
    /// rule refuses, spec M9) is listed after the local hits, never hidden. Mistake caught: the old merge that sorted
    /// every hit by message time (the newer word-beginning and server hits above the whole word).
    @Test func mergeKeepsTheLocalGroupsAndListsServerOnlyHitsAfter() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let room = TestIDs.room("r")
        try await store.store(
            [
                TestEvent.text("new", "reporting soon", at: 9_000), TestEvent.text("far", "a misreport", at: 7_000),
                TestEvent.text("mid", "the report", at: 5_000),
            ], in: room)
        let local = try await store.search("report").hits
        let page = ServerSearchPage(
            results: [
                ServerSearchResult(event: TestIDs.event("far"), room: room, originServerTimestamp: 7_000),
                ServerSearchResult(event: TestIDs.event("mid"), room: room, originServerTimestamp: 5_000),
            ],
            highlights: [UserText("report"), UserText("misreport")], receiveLimit: SearchStore.receiveLimit, continuation: .end)
        let server = try await ServerSearchHitReader(readers: store.readers, plaintext: store.plaintext).hits(of: page)

        // Act
        let merged = SearchMerge.merge(local: local, server: server)

        // Assert
        #expect(local.map(\.event) == ["mid", "new"].map(TestIDs.event))
        #expect(merged.map(\.event) == ["mid", "new", "far"].map(TestIDs.event))
        #expect(merged.first?.emphasis == .serverHighlights([UserText("report"), UserText("misreport")]))
        await store.close()
    }

    /// DC 14.9, SEARCH-08: a server page's hits are labelled against the hits shown when it arrived, a hit the shown
    /// results held as found by both and one only the server returned as found by the server; shown hits the server
    /// did not return get no label.
    @Test func serverLabelsTakenAgainstShownLocalHits() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let room = TestIDs.room("r")
        try await store.store(
            [TestEvent.text("new", "report", at: 9_000), TestEvent.text("mid", "report", at: 5_000), TestEvent.text("old", "planning", at: 1_000)],
            in: room)
        let local = try await store.search("report").hits
        let page = ServerSearchPage(
            results: [
                ServerSearchResult(event: TestIDs.event("mid"), room: room, originServerTimestamp: 5_000),
                ServerSearchResult(event: TestIDs.event("old"), room: room, originServerTimestamp: 1_000),
            ],
            highlights: [], receiveLimit: SearchStore.receiveLimit, continuation: .end)
        let server = try await ServerSearchHitReader(readers: store.readers, plaintext: store.plaintext).hits(of: page)

        // Act
        let labels = SearchMerge.labels(of: server, against: local)

        // Assert
        #expect(labels == [TestIDs.event("mid"): .both, TestIDs.event("old"): .server])
        await store.close()
    }

    /// SEARCH-10: a failed server page is reported once; the pager then stops until `retry`, which resumes from the
    /// page that failed, without URLs or tokens in the failure.
    @Test func serverSearchFailureIsReportedOnceAndStopsUntilRetry() async throws {
        // Arrange
        let source = FlakyServerSearch()
        let pager = ServerSearchPager(source: source, term: UserText("report"), rooms: [TestIDs.room("r")])

        // Act
        let first = await pager.next()
        let failed = await pager.next()
        let stopped = await pager.next()
        await pager.retry()
        let resumed = await pager.next()
        let end = await pager.next()

        // Assert
        #expect(first == .page(FlakyServerSearch.firstPage(in: TestIDs.room("r")), .morePages))
        #expect(failed == .failed(.failed(.serverTransient)))
        #expect(stopped == .stoppedAfterFailure)
        #expect(resumed == .page(FlakyServerSearch.lastPage(in: TestIDs.room("r")), .lastPage))
        #expect(end == .end)
        #expect(source.batches == [nil, "b2", "b2"])
    }

    /// A verification run over an intact index samples every chunk, finds every sample, and rebuilds nothing.
    @Test func verificationOfAnIntactIndexChangesNothing() async throws {
        // Arrange
        let store = try await SearchStore.make()
        try await store.store((0..<40).map { TestEvent.text("v\($0)", "verified text \($0)", at: Int64(1_000 + $0)) }, in: TestIDs.room("r"))
        try await store.write { txn throws(StoreFailure) in try SearchVerificationJob.scheduleRun(in: &txn) }
        let before = try await IndexRows.read(store, room: TestIDs.room("r"))

        // Act
        let chunks = try await store.drain()
        let after = try await IndexRows.read(store, room: TestIDs.room("r"))

        // Assert
        #expect(chunks == Array(repeating: SearchVerificationJob.name, count: 10))
        #expect(after == before)
        await store.close()
    }
}

/// A server search that answers one page, fails once, then answers the last page.
final class FlakyServerSearch: ServerSearchSource {
    /// The batch token of each request, in order.
    private let seen = Mutex<[String?]>([])

    /// A fresh source.
    init() {}

    /// The tokens requested so far.
    var batches: [String?] { seen.withLock { $0 } }

    /// Page 1 with `b2`; a failure on the first request with `b2`; page 2 at the end.
    func search(_ request: ServerSearchRequest) async throws(ServerSearchFailure) -> ServerSearchPage {
        let count = seen.withLock { seen in
            seen.append(request.batch?.token)
            return seen.count
        }
        let room = request.rooms[0]
        switch count {
        case 1:
            return Self.firstPage(in: room)
        case 2:
            throw .failed(.serverTransient)
        default:
            return Self.lastPage(in: room)
        }
    }

    /// The first page: `p1`, then `b2`.
    static func firstPage(in room: RoomId) -> ServerSearchPage {
        ServerSearchPage(
            results: [ServerSearchResult(event: TestIDs.event("p1"), room: room, originServerTimestamp: 1)], highlights: [UserText("report")],
            receiveLimit: SearchStore.receiveLimit, continuation: .more(ServerSearchBatch(token: "b2")))
    }

    /// The last page: `p2`.
    static func lastPage(in room: RoomId) -> ServerSearchPage {
        ServerSearchPage(
            results: [ServerSearchResult(event: TestIDs.event("p2"), room: room, originServerTimestamp: 2)], highlights: [UserText("report")],
            receiveLimit: SearchStore.receiveLimit, continuation: .end)
    }
}
