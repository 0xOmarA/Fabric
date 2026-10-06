package import FabricCore
package import FabricSearch
internal import Observation

/// The search field and its results (ES 1.8.11; DC 14.5; SEARCH-05/08/09): local results first, newest message
/// first, with each room's coverage label; queries carry sequence numbers and only the newest query's results apply.
///
/// Every keystroke that changes the text starts a new query with the next sequence number. A query that a newer one
/// supersedes stops between candidate batches (`SearchSession` answers `.superseded`), and a result that arrives for
/// an older sequence is discarded here too, so the field never shows results for text it no longer holds (Law 19).
/// Failures show once inline with their typed reason (SEARCH-10).
///
/// ```swift
/// search.query("design review", scope: .account)
/// if case .results(let shown) = search.state { list.show(shown.hits) }
/// ```
package final class SearchModel: Observable {
    /// Where queries run.
    private let session: any SearchQuerying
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

    /// A search over `session`.
    package init(session: any SearchQuerying) {
        self.session = session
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
            setState(.results(SearchResults(query: query, hits: earlier + page.hits, coverage: page.coverage, continuation: page.continuation)))
        case .success(.superseded):
            return
        case .failure(let failure):
            setState(.failed(query, failure))
        }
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
