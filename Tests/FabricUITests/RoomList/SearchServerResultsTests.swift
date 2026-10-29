import AppKit
import FabricCore
import FabricPresentation
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import FabricUI
import Synchronization
import Testing

/// "Search older messages on the server" in the search results (ES 1.8.11, DC 14.9, SEARCH-08) over a real account
/// store, with a server source that stores its page's message as the account runtime's islands do.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(1)))
struct SearchServerResultsTests {
    /// Results of a room whose older history is not stored show the server button; pressing it lists the older
    /// message the server returned, labelled "From the server", and the button goes once the server has no more pages.
    @Test func serverButtonListsOlderMessageLabelledFromTheServer() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!server:example.org")
        try await store.join(room, name: "Server", members: [ListsStore.alice])
        _ = try await store.syncLimited([ListsMessage("$new", in: room, body: "budget review", at: 1_700_000_200_000)], prevBatch: "earlier")
        let frames = HandFrameSource()
        let scheduler = FrameScheduler(source: frames)
        let results = SearchResultsViewController(account: ListsStore.account, scheduler: scheduler, open: { _ in })
        let window = SideListsTests.window(for: results)
        let source = StoringServerSearch(store: store, message: ListsMessage("$old", in: room, body: "budget plan", at: 1_700_000_100_000))
        let search = SearchModel(
            session: SearchSession(readers: store.readers, damage: ListsIgnoredDamage()), server: .available(FixedRoomsStarter(source: source, rooms: [room], readers: store.readers)))
        results.show(search)
        search.query("budget", scope: .account)
        await frames.run { results.displayed.count == 1 && scheduler.state == .paused }
        let offer = results.serverOffer

        // Act
        results.serverButton.performClick(nil)
        await frames.run { results.displayed.count == 2 && results.serverOffer == .hidden && scheduler.state == .paused }

        // Assert
        #expect(offer == .enabled)
        #expect(results.displayed.map(\.hit.event) == [try EventId("$new"), try EventId("$old")])
        #expect(results.displayed.map(\.source) == [.local, .server])
        #expect(results.displayed.last?.detail.hasPrefix("From the server") == true)
        #expect(results.serverButton.isHidden)
        #expect(source.requests == 1)
        window.close()
        await store.release()
    }
}

/// A server whose one page stores one message and returns it as the only result.
final class StoringServerSearch: ServerSearchSource {
    /// The store.
    private let store: ListsStore
    /// The message the page stores.
    private let message: ListsMessage
    /// Requests seen.
    private let seen = Mutex(0)

    /// A source storing `message` in `store`.
    init(store: ListsStore, message: ListsMessage) {
        self.store = store
        self.message = message
    }

    /// The number of requests.
    var requests: Int { seen.withLock { $0 } }

    /// Stores the message and returns it as the last page.
    func search(_ request: ServerSearchRequest) async throws(ServerSearchFailure) -> ServerSearchPage {
        seen.withLock { $0 += 1 }
        do {
            _ = try await store.sync([message])
            return ServerSearchPage(
                results: [ServerSearchResult(event: try EventId(message.id), room: message.room, originServerTimestamp: message.timestamp)], highlights: [],
                receiveLimit: ServerInstant(milliseconds: Int64.max), continuation: .end)
        } catch {
            throw .failed(.storageTransient)
        }
    }
}

/// Starts every server search over fixed rooms.
struct FixedRoomsStarter: ServerSearchStarting {
    /// The source.
    let source: StoringServerSearch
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
