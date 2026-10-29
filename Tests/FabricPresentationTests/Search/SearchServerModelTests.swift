import FabricCore
import FabricPresentation
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Synchronization
import Testing

/// "Search older messages on the server" in the search field (DC 14.9; SEARCH-08/10) over DC's real search index,
/// with a scripted server source that stores its page's messages in the store, as the account runtime's islands do.
@MainActor
@Suite(.scratchDirectory, .timeLimit(.minutes(1)))
struct SearchServerModelTests {
    /// A room whose stored history does not reach its start offers the server search; the server's page is stored, the
    /// local query runs again and lists the older message, labelled as found by the server only, while the stored
    /// message the server also returned is labelled as found by both; the server had no more pages, so nothing more is
    /// offered.
    @Test func serverPageIsListedByTheNextLocalQueryWithSourceLabels() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let room = try RoomId("!older:example.org")
        try await store.join(room, name: "Older", members: [PresentationStore.alice])
        _ = try await store.syncLimited([TestMessage("$review", in: room, body: "budget review notes", at: 1_700_000_200_000)], prevBatch: "earlier")
        let source = ScriptedServerSearch(
            store: store,
            script: [
                .page(
                    storing: [TestMessage("$older", in: room, body: "budget older plan", at: 1_700_000_100_000)],
                    results: [
                        ServerSearchResult(event: try EventId("$review"), room: room, originServerTimestamp: 1_700_000_200_000),
                        ServerSearchResult(event: try EventId("$older"), room: room, originServerTimestamp: 1_700_000_100_000),
                    ], continuation: .end)
            ])
        let search = SearchModel(
            session: SearchSession(readers: store.readers, damage: IgnoredDamage()), server: .available(ScriptedStarter(source: source, rooms: [room], readers: store.readers)))
        search.query("budget", scope: .account)
        await untilChanged({ search.serverProgress }, from: nil)
        let offered = search.serverProgress

        // Act
        search.searchServer()
        await untilChanged({ search.serverProgress }, from: .searching)

        // Assert
        #expect(offered == .offered)
        #expect(search.resultEvents == [try EventId("$review"), try EventId("$older")])
        #expect(search.resultSources == [.both, .server])
        #expect(search.serverProgress == .finished)
        #expect(source.batches == [nil])
        await store.release()
    }

    /// A failed server page shows once and leaves the local results; asking again retries the same page, whose
    /// results are then listed; the server offers another page, so the search stays offered.
    @Test func failedServerPageShowsOnceAndAskingAgainRetriesIt() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let room = try RoomId("!retry:example.org")
        try await store.join(room, name: "Retry", members: [PresentationStore.alice])
        _ = try await store.syncLimited([TestMessage("$recent", in: room, body: "budget recent", at: 1_700_000_200_000)], prevBatch: "earlier")
        let source = ScriptedServerSearch(
            store: store,
            script: [
                .failure(.failed(.serverTransient)),
                .page(
                    storing: [TestMessage("$older", in: room, body: "budget older", at: 1_700_000_100_000)],
                    results: [ServerSearchResult(event: try EventId("$older"), room: room, originServerTimestamp: 1_700_000_100_000)],
                    continuation: .more(ServerSearchBatch(token: "next"))),
            ])
        let search = SearchModel(
            session: SearchSession(readers: store.readers, damage: IgnoredDamage()), server: .available(ScriptedStarter(source: source, rooms: [room], readers: store.readers)))
        search.query("budget", scope: .account)
        await untilChanged({ search.serverProgress }, from: nil)

        // Act
        search.searchServer()
        await untilChanged({ search.serverProgress }, from: .searching)
        let failed = search.serverProgress
        let eventsAfterFailure = search.resultEvents
        search.searchServer()
        await untilChanged({ search.serverProgress }, from: .searching)

        // Assert
        #expect(failed == .failed(.failed(.serverTransient)))
        #expect(eventsAfterFailure == [try EventId("$recent")])
        #expect(search.resultEvents == [try EventId("$recent"), try EventId("$older")])
        #expect(search.resultSources == [.local, .server])
        #expect(search.serverProgress == .more)
        #expect(source.batches == [nil, nil])
        await store.release()
    }

    /// A view without a server side never offers the server search, even for partial history, and asking anyway
    /// sends nothing.
    @Test func localOnlyViewNeverOffersOrSendsServerSearch() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let room = try RoomId("!local:example.org")
        try await store.join(room, name: "Local", members: [PresentationStore.alice])
        _ = try await store.syncLimited([TestMessage("$recent", in: room, body: "budget recent", at: 1_700_000_200_000)], prevBatch: "earlier")
        let source = ScriptedServerSearch(store: store, script: [])
        let search = SearchModel(session: SearchSession(readers: store.readers, damage: IgnoredDamage()), server: .localOnly)
        search.query("budget", scope: .account)
        await untilChanged({ search.serverProgress }, from: nil)

        // Act
        search.searchServer()

        // Assert
        #expect(search.serverProgress == .notOffered)
        #expect(search.resultEvents == [try EventId("$recent")])
        #expect(source.batches.isEmpty)
        await store.release()
    }
}

extension SearchModel {
    /// The server search progress of the shown results, nil when none are shown.
    var serverProgress: ServerSearchProgress? {
        if case .results(let results) = state { results.server } else { nil }
    }

    /// The source of each shown hit.
    var resultSources: [SearchResultSource] {
        if case .results(let results) = state { results.hits.map(results.source(of:)) } else { [] }
    }
}

/// Server search over a fixed script of pages; each page's messages are stored before it answers.
final class ScriptedServerSearch: ServerSearchSource {
    /// The store a page is written to.
    private let store: PresentationStore
    /// The pages still to answer, in order.
    private let script: Mutex<[ScriptedServerPage]>
    /// The batch token of each request.
    private let seen = Mutex<[String?]>([])

    /// A source answering `script` over `store`.
    init(store: PresentationStore, script: [ScriptedServerPage]) {
        self.store = store
        self.script = Mutex(script)
    }

    /// The batch tokens requested so far.
    var batches: [String?] { seen.withLock { $0 } }

    /// The next scripted page.
    func search(_ request: ServerSearchRequest) async throws(ServerSearchFailure) -> ServerSearchPage {
        seen.withLock { $0.append(request.batch?.token) }
        let next = script.withLock { $0.isEmpty ? ScriptedServerPage.failure(.failed(.localFault)) : $0.removeFirst() }
        switch next {
        case .failure(let failure):
            throw failure
        case .page(let messages, let results, let continuation):
            do {
                _ = try await store.sync(messages)
            } catch {
                throw .failed(.storageTransient)
            }
            return ServerSearchPage(
                results: results, highlights: [], receiveLimit: ServerInstant(milliseconds: Int64.max), continuation: continuation)
        }
    }
}

/// One scripted server answer.
enum ScriptedServerPage: Sendable {
    /// A page whose messages are stored first.
    case page(storing: [TestMessage], results: [ServerSearchResult], continuation: ServerSearchContinuation)
    /// A failed page.
    case failure(ServerSearchFailure)
}

/// Starts every server search over fixed rooms.
struct ScriptedStarter: ServerSearchStarting {
    /// The source.
    let source: ScriptedServerSearch
    /// The eligible rooms.
    let rooms: [RoomId]
    /// The readers a stored page's hits are read on.
    let readers: ReaderPool

    /// A pager over `rooms`.
    func pager(for query: SearchQuery) async throws(SearchFailure) -> ServerSearchPager {
        ServerSearchPager(source: source, term: query.text, rooms: rooms)
    }

    /// The stored page's hits, read as the production session reads them.
    func hits(of page: ServerSearchPage) async throws(SearchFailure) -> [SearchHit] {
        try await ServerSearchHitReader(readers: readers, plaintext: DecryptedPayloadSearchSource()).hits(of: page)
    }
}
