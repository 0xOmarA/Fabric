internal import FabricCore
package import FabricStore

/// Where "search older messages on the server" starts for one view (DC 14.9, SEARCH-08): the rooms of a query's scope
/// that are eligible (`ServerSearchRooms`, read on a reader, off the writer and off the main actor), a pager over the
/// account runtime's `ServerSearchSource`, which stores each page as islands, and the read of each stored page's hits
/// by event ID (`ServerSearchHitReader`), so every result is listed, the ones the local query cannot match included
/// (CR-W6-14).
///
/// ```swift
/// let server = ServerSearchSession(readers: readers, source: source, plaintext: DecryptedPayloadSearchSource())
/// let pager = try await server.pager(for: query)
/// if case .page(let page, _) = await pager.next() { list(try await server.hits(of: page)) }
/// ```
package final class ServerSearchSession: Sendable {
    /// The readers the eligible rooms are read on.
    private let readers: ReaderPool
    /// The account runtime's transport and island merge.
    private let source: any ServerSearchSource
    /// The read of a stored page's hits.
    private let hitReader: ServerSearchHitReader

    /// A session reading eligibility and hits on `readers` (decrypted payloads from `plaintext`) and searching
    /// through `source`.
    package init(readers: ReaderPool, source: any ServerSearchSource, plaintext: any SearchPlaintextSource) {
        self.readers = readers
        self.source = source
        hitReader = ServerSearchHitReader(readers: readers, plaintext: plaintext)
    }

    /// The listed hits of a page the source stored (`ServerSearchHitReader`).
    package func hits(of page: ServerSearchPage) async throws(SearchFailure) -> [SearchHit] {
        try await hitReader.hits(of: page)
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
