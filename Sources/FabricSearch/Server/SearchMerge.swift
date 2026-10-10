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

/// One result of a merged local and server search.
package struct MergedSearchHit: Sendable, Equatable {
    /// The event.
    package let event: EventId
    /// Its room.
    package let room: RoomId
    /// Where it came from.
    package let source: SearchResultSource
    /// Its clamped message time in milliseconds, the merged order.
    package let milliseconds: Int64
}

/// Merges a local page with server results (DC 14.1, 14.9): de-duplicated by event ID, labelled by source,
/// newest message first.
///
/// Local hits are ordered by their document key; a server result by its `origin_server_ts`, clamped to the same
/// `[0, receive limit]` range as a document key, so a forged future timestamp cannot jump the merged order either.
/// Ties are broken local-first, then by event ID, so the order is total and stable.
package enum SearchMerge {
    /// The merged results.
    package static func merge(local: [SearchHit], server: [ServerSearchResult], receiveLimit: ServerInstant) -> [MergedSearchHit] {
        var merged: [EventId: MergedEntry] = [:]
        for hit in local {
            guard merged[hit.event] == nil else {
                continue
            }
            merged[hit.event] = MergedEntry(
                hit: MergedSearchHit(event: hit.event, room: hit.room, source: .local, milliseconds: hit.key.milliseconds),
                tie: hit.key.rawValue)
        }
        for result in server {
            if let existing = merged[result.event] {
                guard existing.hit.source == .local else {
                    continue
                }
                merged[result.event] = MergedEntry(
                    hit: MergedSearchHit(
                        event: existing.hit.event, room: existing.hit.room, source: .both, milliseconds: existing.hit.milliseconds),
                    tie: existing.tie)
                continue
            }
            let milliseconds = ClampedTimestamp(result.originServerTimestamp, receivedBy: receiveLimit).value
            merged[result.event] = MergedEntry(
                hit: MergedSearchHit(event: result.event, room: result.room, source: .server, milliseconds: milliseconds),
                tie: SearchDocKey.last(of: ClampedTimestamp(milliseconds, receivedBy: receiveLimit)).rawValue)
        }
        return merged.values.sorted(by: MergedEntry.newestFirst).map(\.hit)
    }

    /// The labels of `server`'s results against the local hits shown when they arrived (SEARCH-08): `.both` for a
    /// result the local page already held, `.server` for one only the server returned. Once a page is stored as
    /// islands its results are local too, so the labels are taken against the hits shown before the page and kept
    /// with the results, which the next local query then lists with their text.
    package static func labels(of server: [ServerSearchResult], against local: [SearchHit]) -> [EventId: SearchResultSource] {
        let shown = Set(local.map(\.event))
        var labels: [EventId: SearchResultSource] = [:]
        for result in server {
            labels[result.event] = shown.contains(result.event) ? .both : .server
        }
        return labels
    }
}

/// A merged hit with the key it sorts by.
private struct MergedEntry {
    /// The hit.
    let hit: MergedSearchHit
    /// A local hit's document key, or the last key of a server result's millisecond.
    let tie: Int64

    /// Newest first; at one key, local before server, then by event ID.
    static func newestFirst(_ lhs: MergedEntry, _ rhs: MergedEntry) -> Bool {
        if lhs.hit.milliseconds != rhs.hit.milliseconds {
            return lhs.hit.milliseconds > rhs.hit.milliseconds
        }
        let lhsLocal = lhs.hit.source != .server
        let rhsLocal = rhs.hit.source != .server
        if lhsLocal != rhsLocal {
            return lhsLocal
        }
        if lhs.tie != rhs.tie {
            return lhs.tie > rhs.tie
        }
        return lhs.hit.event.rawValue < rhs.hit.event.rawValue
    }
}

/// Pages through a server search (SEARCH-10): each page is one request; a failure is reported once and stops
/// pagination until `retry`, so an error never loops or repeats.
///
/// ```swift
/// let pager = ServerSearchPager(source: source, term: text, rooms: rooms)
/// switch await pager.next() { case .page(let results, _): ...; case .failed(let failure): showOnce(failure); ... }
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
                return .page(page.results, .morePages)
            case .end:
                state = .finished
                return .page(page.results, .lastPage)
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
    /// Results of one page, and whether the server offers another.
    case page([ServerSearchResult], ServerSearchRemainder)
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
