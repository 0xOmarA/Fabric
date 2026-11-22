/// Whether the history sync runs (`HistoryFetch`): on in every production build from sign-in (the owner's order of
/// 2026-11-22: "as soon as I sign in the client would begin syncing everything from the server"; it replaces the lead's
/// decision of 2026-11-17 that kept it off). A bundle assembled for a test suite and a test that builds the environment
/// itself keep it off unless they turn it on, so no other test's requests move.
///
/// It is read once per process at launch: by the app's launch options into `RuntimeEnvironment.historyFetch`, from
/// `variable` only in a bundle assembled for a test suite (a production bundle ignores it), and by a test that builds the
/// environment itself. With it off, the account runtime starts no fetch: no loop, no task, no timer.
///
/// ```swift
/// let choice = HistoryFetchChoice(suiteValue: environment[HistoryFetchChoice.variable]) ?? .suiteDefault
/// ```
package enum HistoryFetchChoice: String, Sendable, Hashable, CaseIterable {
    /// No fetch: history arrives only as it does without one (scrolling, links, notifications, server search).
    case off
    /// The fetch runs in the app's lease of each account.
    case on

    /// What every production build does: on.
    package static let shipped = HistoryFetchChoice.on
    /// What a suite bundle or a test does unless it names a choice: off.
    package static let suiteDefault = HistoryFetchChoice.off

    /// The environment variable a suite bundle reads.
    package static let variable = "FABRIC_SUITE_HISTORY_FETCH"

    /// The choice a suite's `value` names; nil when unset or naming no choice, which leaves `suiteDefault`.
    package init?(suiteValue value: String?) {
        guard let value, let choice = HistoryFetchChoice(rawValue: value) else {
            return nil
        }
        self = choice
    }
}
