internal import FabricCore
package import FabricStore

/// Where "search older messages on the server" starts for one view (DC 14.9, SEARCH-08): the rooms of a query's scope
/// that are eligible (`ServerSearchRooms`, read on a reader, off the writer and off the main actor) and a pager over the
/// account runtime's `ServerSearchSource`, which stores each page as islands so the next local query lists its
/// results.
///
/// ```swift
/// let server = ServerSearchSession(readers: readers, source: source)
/// let pager = try await server.pager(for: query)
/// if case .page(let results, _) = await pager.next() { label(results); rerunLocal(query) }
/// ```
package final class ServerSearchSession: Sendable {
    /// The readers the eligible rooms are read on.
    private let readers: ReaderPool
    /// The account runtime's transport and island merge.
    private let source: any ServerSearchSource

    /// A session reading eligibility on `readers` and searching through `source`.
    package init(readers: ReaderPool, source: any ServerSearchSource) {
        self.readers = readers
        self.source = source
    }

    /// The pager of `query`'s server search over the eligible rooms of its scope (none: the pager ends at once).
    package func pager(for query: SearchQuery) async throws(SearchFailure) -> ServerSearchPager {
        let scope = query.scope
        let rooms: [RoomId]
        do throws(StoreFailure) {
            rooms = try await readers.read { snapshot throws(StoreFailure) in try ServerSearchRooms.eligible(in: scope, snapshot: snapshot) }.value
        } catch {
            switch error {
            case .sealingKeyUnavailable(let reason): throw .keyUnavailable(reason)
            default: throw .store(error)
            }
        }
        return ServerSearchPager(source: source, term: query.text, rooms: rooms)
    }
}
