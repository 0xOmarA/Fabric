package import Foundation

/// Production uses the search file with a blind-index fallback. Suite launches can force either implementation.
/// Ignore the obsolete Advanced preference in both processes.
package enum SearchEngineChoice: String, Sendable, Hashable, CaseIterable {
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
