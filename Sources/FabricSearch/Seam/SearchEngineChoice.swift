/// Which engine answers message search (`docs/research/search-spec-proposal.md#the-search-engine-contract`): today's blind index, or the
/// search file (search engine options, option d). The switch is read once per process at launch, by the app's and the
/// agent's launch options and by the test host, into `RuntimeEnvironment.search`; nothing else reads it, so the window
/// and the tool for programs never ask different engines.
///
/// A production bundle always uses `shipped`, which the lead turns in one commit. A bundle assembled for a test suite
/// reads `variable` (and the agent's launchd job is given it), so a test copy can run either engine; a unit test passes
/// the choice to `MessageSearchEngines` directly.
///
/// ```swift
/// let choice = SearchEngineChoice(suiteValue: environment[SearchEngineChoice.variable]) ?? .shipped
/// ```
package enum SearchEngineChoice: String, Sendable, Hashable, CaseIterable {
    /// Today's blind index (`Sources/FabricSearch/Query`, `Index`, `Tokens`).
    case blindIndex = "blind-index"
    /// The search file: the analyser, the writer and the reader.
    case searchFile = "search-file"

    /// The engine every production build uses: today's, until the lead turns the switch.
    package static let shipped = SearchEngineChoice.blindIndex

    /// The environment variable a suite bundle reads, in the app, the agent's launchd job and the test host.
    package static let variable = "FABRIC_SUITE_SEARCH_ENGINE"

    /// The choice a suite's `value` names; nil when unset or naming no engine, which leaves `shipped`.
    package init?(suiteValue value: String?) {
        guard let value, let choice = SearchEngineChoice(rawValue: value) else {
            return nil
        }
        self = choice
    }
}
