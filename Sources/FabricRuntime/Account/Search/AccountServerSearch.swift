package import FabricAPI
package import FabricCore
package import FabricSearch
internal import FabricStore
package import FabricSync

/// "Search older messages on the server" of one lease (DC 14.9, SEARCH-08/10): FabricSearch's `ServerSearchSource`
/// over the generated `search` endpoint and FabricSync's island merge, which the runtime alone sees together (G2).
///
/// Each page is one `POST /search` (`ServerSearchWire`); its results and their context are stored as islands with
/// `Arrival.serverSearch` in one commit through the lease's writer (`ServerSearchIslands`), where `SearchIndex`
/// indexes them inline, so opening a result needs no further request and the next local query finds it. A result of
/// a room the request did not name is left out. A failed request or commit is one typed failure, shown once by the
/// pager, and carries no URL, token or term (SEARCH-10).
///
/// ```swift
/// let source = runtime.serverSearch(sender: sender, time: time)
/// let pager = ServerSearchPager(source: source, term: text, rooms: eligible)
/// ```
package struct AccountServerSearch: ServerSearchSource {
    /// The coordinator.
    private let sender: any RequestSender
    /// The account the requests are sent for.
    private let scope: RequestScope
    /// The island merge of each page.
    private let islands: ServerSearchIslands

    /// A source for `account` storing its pages through `islands`.
    package init(sender: any RequestSender, account: AccountKey, islands: ServerSearchIslands) {
        self.sender = sender
        scope = .account(account)
        self.islands = islands
    }

    /// One page: the request, then the islands of its results.
    package func search(_ request: ServerSearchRequest) async throws(ServerSearchFailure) -> ServerSearchPage {
        let trace = TraceID.random()
        let received: Received<SearchResponse>
        do {
            received = try await sender.read(
                ServerSearchWire.endpoint(for: request), scope: scope, options: ReadOptions(base: SendOptions(priority: .userInitiated, trace: trace)))
        } catch {
            throw .failed(error.failureClass ?? .outcomeUnknown)
        }
        let events = received.value.searchCategories.roomEvents
        let stored: [StoredSearchResult]
        do {
            stored = try await islands.store(events?.results ?? [], receivedAt: received.receivedAt, rooms: Set(request.rooms), trace: trace)
        } catch {
            throw .failed(error.failureClass(under: .salvageReadOnly))
        }
        let continuation: ServerSearchContinuation = events?.nextBatch.map { .more(ServerSearchBatch(token: $0)) } ?? .end
        return ServerSearchPage(
            results: stored.map { ServerSearchResult(event: $0.event, room: $0.room, originServerTimestamp: $0.originServerTimestamp) },
            continuation: continuation)
    }
}
