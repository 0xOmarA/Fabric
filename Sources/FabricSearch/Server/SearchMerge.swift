package import FabricCore

/// Where a merged result came from (SEARCH-08: results are labelled by source).
package enum SearchResultSource: Sendable, Equatable {
    /// Found by the local index only.
    case local
    /// Returned by the server only (history Fabric has not stored).
    case server
    /// Found by both; shown once.
    case both
}

/// Merges the local hits with a server search's hits (DC 14.1, 14.5 "Order", 14.9; SEARCH-08; CR-W6-14): one list,
/// de-duplicated by event ID.
///
/// The local hits keep their order (whole-word hits newest first, then word-beginning hits newest first): a server
/// hit the local search also found takes the local hit's place. Every other server hit is listed after them, newest
/// message first, including the ones the local rule refuses (the server's own matching, such as a stemmed word, a
/// room name or topic change, or a word that only contains the term), so a server page never takes a slot and shows
/// nothing. A server hit has its document's key, or the last key of its clamped millisecond when the index holds no
/// document for it, so a forged future timestamp cannot jump the order either. Ties are broken by event ID, so the
/// order is total and stable.
package enum SearchMerge {
    /// The merged hits. An event both sides hold is listed once, in the local hit's place, as the server's hit (the
    /// same effective text, with the server's highlights).
    package static func merge(local: [SearchHit], server: [SearchHit]) -> [SearchHit] {
        var fromServer: [EventId: SearchHit] = [:]
        for hit in server {
            fromServer[hit.event] = hit
        }
        var listed = Set<EventId>()
        var merged: [SearchHit] = []
        for hit in local where listed.insert(hit.event).inserted {
            merged.append(fromServer[hit.event] ?? hit)
        }
        let serverOnly = fromServer.values.filter { !listed.contains($0.event) }.sorted { lhs, rhs in
            lhs.key != rhs.key ? lhs.key > rhs.key : lhs.event.rawValue < rhs.event.rawValue
        }
        return merged + serverOnly
    }

    /// The labels of a server page's hits against the hits shown when it arrived (SEARCH-08): `.both` for a hit the
    /// shown results already held, `.server` for one only the server returned. Once a page is stored as islands its
    /// events are local too, so the labels are taken against the hits shown before the page and kept with the query's
    /// results.
    package static func labels(of server: [SearchHit], against shown: [SearchHit]) -> [EventId: SearchResultSource] {
        let held = Set(shown.map(\.event))
        var labels: [EventId: SearchResultSource] = [:]
        for hit in server {
            labels[hit.event] = held.contains(hit.event) ? .both : .server
        }
        return labels
    }
}

/// Pages through a server search (SEARCH-10): each page is one request; a failure is reported once and stops
/// pagination until `retry`, so an error never loops or repeats.
///
/// ```swift
/// let pager = ServerSearchPager(source: source, term: text, rooms: rooms)
/// switch await pager.next() { case .page(let page, _): ...; case .failed(let failure): showOnce(failure); ... }
/// ```
package actor ServerSearchPager {
    /// The transport.
    private let source: any ServerSearchSource
    /// The term.
    private let term: UserText
    /// The rooms of the filter.
    private let rooms: [RoomId]
    /// Where the pager stands.
    private var state: PagerState = .ready(nil)

    /// A pager for `term` over `rooms`.
    package init(source: any ServerSearchSource, term: UserText, rooms: [RoomId]) {
        self.source = source
        self.term = term
        self.rooms = rooms
    }

    /// The next page, the end, the one report of a failure, or the stop that follows a failure.
    package func next() async -> ServerSearchStep {
        guard case .ready(let batch) = state else {
            return state == .finished ? .end : .stoppedAfterFailure
        }
        guard !rooms.isEmpty else {
            state = .finished
            return .end
        }
        do throws(ServerSearchFailure) {
            let page = try await source.search(ServerSearchRequest(term: term, rooms: rooms, batch: batch))
            switch page.continuation {
            case .more(let next):
                state = .ready(next)
                return .page(page, .morePages)
            case .end:
                state = .finished
                return .page(page, .lastPage)
            }
        } catch {
            state = .failed(batch)
            return .failed(error)
        }
    }

    /// Resumes after a failure from the page that failed.
    package func retry() {
        if case .failed(let batch) = state {
            state = .ready(batch)
        }
    }
}

/// What `ServerSearchPager.next` produced.
package enum ServerSearchStep: Sendable, Equatable {
    /// One page (its results and highlights), and whether the server offers another.
    case page(ServerSearchPage, ServerSearchRemainder)
    /// No more pages.
    case end
    /// The page failed; shown once inline.
    case failed(ServerSearchFailure)
    /// A previous page failed and `retry` was not called.
    case stoppedAfterFailure
}

/// Whether a page was the server's last, so "search older messages on the server" is offered again only when
/// another page exists.
package enum ServerSearchRemainder: Sendable, Equatable {
    /// The server offers another page.
    case morePages
    /// No more pages.
    case lastPage
}

/// Where a pager stands.
private enum PagerState: Equatable {
    /// The next request uses this batch (nil for the first page).
    case ready(ServerSearchBatch?)
    /// The request with this batch failed.
    case failed(ServerSearchBatch?)
    /// No more pages.
    case finished
}
