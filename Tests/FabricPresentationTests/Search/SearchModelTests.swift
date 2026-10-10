import FabricCore
import FabricPresentation
import FabricSearch
import FabricTestScratchTesting
import Synchronization
import Testing

/// The search field over DC's real search index (ES 1.8.11; DC 14.5; SEARCH-05, Law 19): only the newest query's
/// results apply.
@MainActor
@Suite(.scratchDirectory, .timeLimit(.minutes(1)))
struct SearchModelTests {
    /// The first query's page is held back after DC answered it while the user types a second query; the second
    /// query's page is shown, and when the first page is delivered afterwards it is not shown.
    @Test func olderQueryResultsNeverReplaceNewerOnes() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let room = try RoomId("!search:example.org")
        try await store.join(room, name: "Search", members: [PresentationStore.alice])
        try await store.sync([
            TestMessage("$plan", in: room, body: "budget plan for spring", at: 1_700_000_100_000),
            TestMessage("$review", in: room, body: "budget review notes", at: 1_700_000_200_000),
        ])
        let gate = GatedSearch(SearchSession(readers: store.readers, damage: IgnoredDamage()), holding: 1)
        let search = SearchModel(session: gate, server: .localOnly)
        search.query("budget", scope: .account)
        await gate.untilHeld()

        // Act
        search.query("review", scope: .account)
        await untilChanged({ search.resultSequence }, from: 0)
        gate.releaseHeld()
        await untilChanged({ search.discardedResults }, from: 0)

        // Assert
        #expect(search.discardedResults == 1)
        #expect(search.sequence == 2)
        #expect(search.resultSequence == 2)
        #expect(search.resultEvents == [try EventId("$review")])
        await store.release()
    }
}

/// What the search model shows, reduced for assertions.
extension SearchModel {
    /// The sequence of the shown results, 0 when none are shown.
    var resultSequence: UInt64 {
        if case .results(let results) = state { results.query.sequence } else { 0 }
    }

    /// The events of the shown results.
    var resultEvents: [EventId] {
        if case .results(let results) = state { results.hits.map(\.event) } else { [] }
    }
}

/// A search session wrapper that runs every query on the real session but holds the answer of one sequence until the
/// test releases it, so an older page can be delivered after a newer one.
final class GatedSearch: SearchQuerying {
    /// The real session.
    private let inner: SearchSession
    /// The sequence whose answer is held.
    private let held: UInt64
    /// The held answer's release and the test waiting for it.
    private let state = Mutex(GateState())

    /// A wrapper of `inner` holding the answer of `sequence`.
    init(_ inner: SearchSession, holding sequence: UInt64) {
        self.inner = inner
        held = sequence
    }

    /// Runs `query`; the held sequence's answer waits for `releaseHeld()`.
    func firstPage(_ query: SearchQuery) async throws(SearchFailure) -> SearchOutcome {
        let outcome = try await inner.firstPage(query)
        guard query.sequence == held else {
            return outcome
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let watcher = state.withLock { state in
                state.release = continuation
                defer { state.watcher = nil }
                return state.watcher
            }
            watcher?.resume()
        }
        return outcome
    }

    /// Runs `query`'s next page.
    func nextPage(_ query: SearchQuery, after cursor: SearchCursor) async throws(SearchFailure) -> SearchOutcome {
        try await inner.nextPage(query, after: cursor)
    }

    /// Suspends until the held answer is waiting.
    func untilHeld() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = state.withLock { state -> Bool in
                guard state.release == nil else {
                    return true
                }
                state.watcher = continuation
                return false
            }
            if ready {
                continuation.resume()
            }
        }
    }

    /// Releases the held answer.
    func releaseHeld() {
        let release = state.withLock { state in
            defer { state.release = nil }
            return state.release
        }
        release?.resume()
    }
}

/// The gate's state.
private struct GateState {
    /// Resumes the held answer.
    var release: CheckedContinuation<Void, Never>?
    /// The test waiting for the hold.
    var watcher: CheckedContinuation<Void, Never>?
}

/// A damage sink that ignores reports (no damage happens in these tests).
struct IgnoredDamage: SearchDamageSink {
    /// Ignores the report.
    func damaged(_ target: SearchRebuildTarget) async {}
}
