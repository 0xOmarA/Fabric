package import Foundation

/// Which engine answers message search (`docs/research/search-spec-proposal.md#the-search-engine-contract`): the earlier blind index, or the
/// search file (search engine options, option d). The switch is read once per process at launch, by the app's and the
/// agent's launch options and by the test host, into `RuntimeEnvironment.search`; nothing else reads it, so the window
/// and the tool for programs never ask different engines.
///
/// The person never chooses it: the app and its background process launch with `shipped`, and drop a choice an earlier
/// build saved from its Advanced setting (the owner's report 7 of 2026-11-22: "Earlier search should not be an option
/// to users"). Only a suite bundle can override it, with `variable`, which the agent's launchd job also receives.
///
/// ```swift
/// let choice = SearchEngineChoice(suiteValue: environment[SearchEngineChoice.variable]) ?? .launchChoice(clearing: defaults)
/// ```
package enum SearchEngineChoice: String, Sendable, Hashable, CaseIterable {
    /// Today's blind index (`Sources/FabricSearch/Query`, `Index`, `Tokens`).
    case blindIndex = "blind-index"
    /// The search file: the analyser, the writer and the reader.
    case searchFile = "search-file"

    /// The launch choice when no preference is stored.
    package static let shipped = SearchEngineChoice.searchFile

    /// The key an earlier build kept the person's choice under in the bundle's user defaults.
    private static let preferenceKey = "FabricSearchEngine"

    /// The choice a launch takes: always `shipped`. A choice an earlier build saved in `defaults` is removed, so the
    /// earlier search never comes back.
    package static func launchChoice(clearing defaults: UserDefaults) -> SearchEngineChoice {
        defaults.removeObject(forKey: preferenceKey)
        return .shipped
    }

    /// The environment variable a suite bundle reads, in the app, the agent's launchd job and the test host.
    package static let variable = "FABRIC_SUITE_SEARCH_ENGINE"

    /// The choice a suite's `value` names, or nil to keep the launch preference.
    package init?(suiteValue value: String?) {
        guard let value, let choice = SearchEngineChoice(rawValue: value) else {
            return nil
        }
        self = choice
    }
}
