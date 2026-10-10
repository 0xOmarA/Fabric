package import FabricCore
package import FabricSearch
internal import FabricStore
internal import Observation

/// The search field and its results (ES 1.8.11; DC 14.5; SEARCH-05/08/09): local results first, newest message
/// first, with each room's coverage label; queries carry sequence numbers and only the newest query's results apply.
///
/// Every keystroke that changes the text starts a new query with the next sequence number. A query that a newer one
/// supersedes stops between candidate batches (`SearchSession` answers `.superseded`), and a result that arrives for
/// an older sequence is discarded here too, so the field never shows results for text it no longer holds (Law 19).
/// Failures show once inline with their typed reason (SEARCH-10).
///
/// When a searched room's stored history does not reach its start, "search older messages on the server" is offered
/// (DC 14.9): `searchServer()` asks the server for one page through the account runtime, which stores the page's
/// results and their context as islands where the index takes them in; the local query then runs again and lists them
/// with their text, each result the server returned labelled by source (SEARCH-08). A failed page shows once and stops
/// the server search until asked again, which retries that page (SEARCH-10).
///
/// ```swift
/// search.query("design review", scope: .account)
/// if case .results(let shown) = search.state { list.show(shown.hits) }
/// if case .results(let shown) = search.state, shown.server == .offered { search.searchServer() }
/// ```
package final class SearchModel: Observable {
    /// Where queries run.
    private let session: any SearchQuerying
    /// Where server searches start, if anywhere.
    private let server: SearchServerSide
    /// The server search of the shown query, once one started.
    private var serverRun: ServerRun?
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The query tasks.
    private let tasks = ModelTasks()
    /// The sequence of the newest query started.
    private var newest: UInt64 = 0
    /// What the field shows.
    private var storedState = SearchState.idle
    /// Answers that arrived for an older query and were not shown.
    private var storedDiscarded = 0

    /// A search over `session`, searching older history through `server`.
    package init(session: any SearchQuerying, server: SearchServerSide) {
        self.session = session
        self.server = server
    }

    /// What the field shows.
    package var state: SearchState {
        registrar.access(self, keyPath: \.state)
        return storedState
    }

    /// The sequence number of the newest query.
    package var sequence: UInt64 {
        newest
    }

    /// How many answers arrived for an older query and were not shown (tests and diagnostics).
    package var discardedResults: Int {
        registrar.access(self, keyPath: \.discardedResults)
        return storedDiscarded
    }

    /// Searches `text` in `scope` (an empty text clears the results).
    package func query(_ text: String, scope: SearchScope) {
        newest &+= 1
        guard !text.isEmpty else {
            setState(.idle)
            return
        }
        let query = SearchQuery(text: UserText(text), scope: scope, sequence: newest)
        setState(.searching(query))
        let session = session
        tasks.spawn { [weak self] in
            let result: Result<SearchOutcome, SearchFailure>
            do throws(SearchFailure) {
                result = .success(try await session.firstPage(query))
            } catch {
                result = .failure(error)
            }
            self?.finished(query, appending: [], result)
        }
    }

    /// Asks the server for the next page of older results of the shown query (DC 14.9); does nothing unless the shown
    /// results offer it.
    package func searchServer() {
        guard case .results(let shown) = storedState, case .available(let starter) = server else {
            return
        }
        let retrying: Bool
        switch shown.server {
        case .offered, .more: retrying = false
        case .failed: retrying = true
        case .notOffered, .searching, .finished: return
        }
        let query = shown.query
        let existing = serverRun.flatMap { $0.sequence == query.sequence ? $0.pager : nil }
        let session = session
        setState(.results(shown.replacing(server: .searching)))
        tasks.spawn { [weak self] in
            let answer: ServerAnswer
            do throws(SearchFailure) {
                let pager: ServerSearchPager
                if let existing {
                    pager = existing
                } else {
                    pager = try await starter.pager(for: query)
                }
                if retrying {
                    await pager.retry()
                }
                let step = await pager.next()
                switch step {
                case .page(let results, let remainder):
                    answer = .page(pager, results, remainder, try await session.firstPage(query))
                case .end, .stoppedAfterFailure:
                    answer = .ended(pager)
                case .failed(let failure):
                    answer = .failed(pager, failure)
                }
            } catch {
                answer = .local(error)
            }
            self?.serverFinished(query, answer)
        }
    }

    /// Asks for the next page of the shown results.
    package func loadMore() {
        guard case .results(let shown) = storedState, case .more(let cursor) = shown.continuation else {
            return
        }
        let query = shown.query
        let session = session
        let earlier = shown.hits
        tasks.spawn { [weak self] in
            let result: Result<SearchOutcome, SearchFailure>
            do throws(SearchFailure) {
                result = .success(try await session.nextPage(query, after: cursor))
            } catch {
                result = .failure(error)
            }
            self?.finished(query, appending: earlier, result)
        }
    }

    /// Takes a query's end: applied only when it is still the newest query.
    private func finished(_ query: SearchQuery, appending earlier: [SearchHit], _ result: Result<SearchOutcome, SearchFailure>) {
        guard query.sequence == newest else {
            registrar.withMutation(of: self, keyPath: \.discardedResults) {
                storedDiscarded += 1
            }
            return
        }
        switch result {
        case .success(.page(let page)):
            let previous: SearchResults? = if case .results(let shown) = storedState, shown.query == query { shown } else { nil }
            let sources = previous?.sources ?? [:]
            let progress: ServerSearchProgress =
                switch previous?.server {
                case .some(.notOffered), .none: offer(for: page.coverage)
                case .some(let kept): kept
                }
            setState(
                .results(
                    SearchResults(
                        query: query, hits: earlier + page.hits, coverage: page.coverage, continuation: page.continuation, sources: sources,
                        server: progress)))
        case .success(.superseded):
            return
        case .failure(let failure):
            setState(.failed(query, failure))
        }
    }

    /// Takes a server page's end: applied only while its query is still the newest one shown.
    private func serverFinished(_ query: SearchQuery, _ answer: ServerAnswer) {
        guard query.sequence == newest, case .results(let shown) = storedState, shown.query == query else {
            registrar.withMutation(of: self, keyPath: \.discardedResults) {
                storedDiscarded += 1
            }
            return
        }
        switch answer {
        case .page(let pager, let results, let remainder, let refreshed):
            serverRun = ServerRun(sequence: query.sequence, pager: pager)
            let progress: ServerSearchProgress = remainder == .morePages ? .more : .finished
            let sources = SearchMerge.labels(of: results, against: shown.hits).merging(shown.sources) { _, earlier in earlier }
            guard case .page(let page) = refreshed else {
                setState(.results(shown.replacing(server: progress).replacing(sources: sources)))
                return
            }
            setState(
                .results(
                    SearchResults(
                        query: query, hits: page.hits, coverage: page.coverage, continuation: page.continuation, sources: sources, server: progress)))
        case .ended(let pager):
            serverRun = ServerRun(sequence: query.sequence, pager: pager)
            setState(.results(shown.replacing(server: .finished)))
        case .failed(let pager, let failure):
            serverRun = ServerRun(sequence: query.sequence, pager: pager)
            setState(.results(shown.replacing(server: .failed(failure))))
        case .local(let failure):
            setState(.failed(query, failure))
        }
    }

    /// What a fresh query's results offer: a server search when the model has a server side and a searched room's
    /// stored history does not reach its start.
    private func offer(for coverage: [RoomId: SearchCoverage]) -> ServerSearchProgress {
        guard case .available = server, coverage.values.contains(where: { $0.history == .gapsRemain }) else {
            return .notOffered
        }
        return .offered
    }

    /// Replaces the state.
    private func setState(_ state: SearchState) {
        registrar.withMutation(of: self, keyPath: \.state) {
            storedState = state
        }
    }
}

/// What the search field shows.
package enum SearchState {
    /// No query.
    case idle
    /// This query runs.
    case searching(SearchQuery)
    /// The newest query's results.
    case results(SearchResults)
    /// The newest query failed (shown once inline).
    case failed(SearchQuery, SearchFailure)
}

/// The results of one query.
package struct SearchResults {
    /// The query.
    package let query: SearchQuery
    /// The hits so far, newest message first.
    package let hits: [SearchHit]
    /// Each searched room's coverage, labelled beside its results.
    package let coverage: [RoomId: SearchCoverage]
    /// Whether another page exists.
    package let continuation: SearchContinuation
    /// The source of every hit a server search returned (`.server` or `.both`); a hit not listed was found locally only.
    package let sources: [EventId: SearchResultSource]
    /// Where "search older messages on the server" stands for this query.
    package let server: ServerSearchProgress

    /// Where `hit` was found (SEARCH-08).
    package func source(of hit: SearchHit) -> SearchResultSource {
        sources[hit.event] ?? .local
    }

    /// The same results with the server search at `progress`.
    func replacing(server progress: ServerSearchProgress) -> SearchResults {
        SearchResults(query: query, hits: hits, coverage: coverage, continuation: continuation, sources: sources, server: progress)
    }

    /// The same results with `labels` as the sources.
    func replacing(sources labels: [EventId: SearchResultSource]) -> SearchResults {
        SearchResults(query: query, hits: hits, coverage: coverage, continuation: continuation, sources: labels, server: server)
    }
}

/// Where "search older messages on the server" stands for the shown query (DC 14.9, SEARCH-08/10).
package enum ServerSearchProgress: Sendable, Equatable {
    /// Every searched room's stored history reaches its start, or the view has no server side: nothing to offer.
    case notOffered
    /// Offered and not asked yet.
    case offered
    /// A page is on its way.
    case searching
    /// The server offers another page.
    case more
    /// The server has no more pages.
    case finished
    /// The last page failed; shown once; asking again retries it.
    case failed(ServerSearchFailure)
}

/// Whether a search view can search the server (an account's search pane can; a view without an owner path cannot).
package enum SearchServerSide: Sendable {
    /// Local results only.
    case localOnly
    /// Server searches start here.
    case available(any ServerSearchStarting)
}

/// Where server searches start: the view's `ServerSearchSession`.
nonisolated package protocol ServerSearchStarting: Sendable {
    /// The pager of `query`'s server search over the eligible rooms of its scope.
    func pager(for query: SearchQuery) async throws(SearchFailure) -> ServerSearchPager
}

/// The server search session serves the search field.
extension ServerSearchSession: ServerSearchStarting {}

/// The server search of one query: its sequence and its pager, kept so the next page continues where it stopped.
private struct ServerRun {
    /// The query's sequence.
    let sequence: UInt64
    /// The pager.
    let pager: ServerSearchPager
}

/// How a server page ended.
private enum ServerAnswer: Sendable {
    /// A page arrived and was stored; the local query ran again.
    case page(ServerSearchPager, [ServerSearchResult], ServerSearchRemainder, SearchOutcome)
    /// No more pages.
    case ended(ServerSearchPager)
    /// The page failed.
    case failed(ServerSearchPager, ServerSearchFailure)
    /// The eligible rooms or the local query could not be read.
    case local(SearchFailure)
}

/// Where searches run: the view's `SearchSession`.
nonisolated package protocol SearchQuerying: Sendable {
    /// The first page of `query`.
    func firstPage(_ query: SearchQuery) async throws(SearchFailure) -> SearchOutcome
    /// The page of `query` after `cursor`.
    func nextPage(_ query: SearchQuery, after cursor: SearchCursor) async throws(SearchFailure) -> SearchOutcome
}

/// The search session serves the search field.
extension SearchSession: SearchQuerying {}
