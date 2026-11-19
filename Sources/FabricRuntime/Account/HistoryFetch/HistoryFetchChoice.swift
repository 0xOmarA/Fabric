/// Whether the history fetch for search runs (`HistoryFetch`; the lead's decision of 2026-11-17 13:02): off in every
/// production build until the lead turns it on in one commit, once the bound on key requests from fetched pages, the
/// pauses on an expensive or constrained network, during a call and below a free-disk floor, the pause below half
/// charge, the Settings switch with the quiet line, and "a live message shown no later" are on develop.
///
/// It is read once per process at launch: by the app's launch options into `RuntimeEnvironment.historyFetch`, from
/// `variable` only in a bundle assembled for a test suite (a production bundle ignores it), and by a test that builds the
/// environment itself. With it off, the account runtime starts no fetch: no loop, no task, no timer.
///
/// ```swift
/// let choice = HistoryFetchChoice(suiteValue: environment[HistoryFetchChoice.variable]) ?? .shipped
/// ```
package enum HistoryFetchChoice: String, Sendable, Hashable, CaseIterable {
    /// No fetch: history arrives only as it does without one (scrolling, links, notifications, server search).
    case off
    /// The fetch runs in the app's lease of each account.
    case on

    /// What every production build does: off, until the lead turns it on.
    package static let shipped = HistoryFetchChoice.off

    /// The environment variable a suite bundle reads.
    package static let variable = "FABRIC_SUITE_HISTORY_FETCH"

    /// The choice a suite's `value` names; nil when unset or naming no choice, which leaves `shipped`.
    package init?(suiteValue value: String?) {
        guard let value, let choice = HistoryFetchChoice(rawValue: value) else {
            return nil
        }
        self = choice
    }
}
