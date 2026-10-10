package import FabricCore
package import FabricSearch
package import FabricStore
internal import Foundation
internal import os

/// Finds people by what the user typed: DC 14.6's people search (local people, the server's user directory, and a
/// typed user ID through its profile), behind a protocol so the forms are tested against every answer.
nonisolated package protocol PeopleFinding: Sendable {
    /// The people matching `text`; damage of the local people tables is thrown.
    func people(matching text: UserText) async throws(StoreFailure) -> PeopleSearchResult
}

/// FabricSearch's people search is the production finder.
nonisolated extension PeopleSearch: PeopleFinding {}

/// What the suggestions under a people field show.
nonisolated package enum PeopleSuggestions: Sendable, Equatable {
    /// Nothing is typed, so nothing is suggested.
    case none
    /// The search for the typed text runs.
    case searching
    /// The people found, best first, and the server failure to name once when the server's part failed.
    case found(people: [PersonResult], serverFailure: PeopleDirectoryFailure?)
    /// The local people directory cannot be read now (damage the owner rebuilds).
    case unavailable
    /// No answer in time.
    case timedOut
}

/// The answer of one search, as the runner carries it.
nonisolated private enum PeopleAnswer: Sendable, Equatable {
    /// The search ended.
    case found(PeopleSearchResult)
    /// The local directory failed.
    case unavailable
}

/// The model of the people suggestions of the invite form (ES 1.8.1, DC 14.6, SEARCH-06): each change of the typed
/// text starts a search that makes the earlier one stale, so suggestions of older text never appear under newer text
/// (the query sequence rule of ES 1.8.11); a pasted user ID always yields that user, even one who shares no room.
///
/// ```swift
/// suggestions.search("@stranger:example.org")
/// ```
package final class PeopleSuggestionsModel: StateModel<PeopleSuggestions> {
    /// How long a search may take before the form says so.
    package static let limit = Duration.seconds(30)

    /// The search.
    private let finder: any PeopleFinding
    /// Bounds searches and drops stale ones.
    private let runner: AttemptRunner<PeopleAnswer>

    /// Suggestions found through `finder`.
    package init(finder: any PeopleFinding, clock: any Clock<Duration> = ContinuousClock()) {
        self.finder = finder
        runner = AttemptRunner(clock: clock)
        super.init(.none)
    }

    /// The number of tasks still running (tests and diagnostics).
    package var runningTasks: Int {
        runner.runningTasks
    }

    /// Searches for `text`; empty text clears the suggestions.
    package func search(_ text: String) {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else {
            runner.cancel()
            move(to: .none)
            return
        }
        move(to: .searching)
        let finder = finder
        runner.start(limit: Self.limit, operation: { await Self.answer(of: finder, for: typed) }) { [weak self] end in
            switch end {
            case .finished(.found(let result)): self?.move(to: .found(people: result.people, serverFailure: result.serverFailure))
            case .finished(.unavailable): self?.move(to: .unavailable)
            case .timedOut: self?.move(to: .timedOut)
            }
        }
    }

    /// Clears the suggestions and drops the search that runs.
    package func clear() {
        runner.cancel()
        move(to: .none)
    }

    /// The answer of `finder` for `typed`.
    nonisolated private static func answer(of finder: any PeopleFinding, for typed: String) async -> PeopleAnswer {
        do {
            return .found(try await finder.people(matching: UserText(typed)))
        } catch {
            Log.ui.error("people search could not read the local people: \(String(describing: error), privacy: .public)")
            return .unavailable
        }
    }
}
