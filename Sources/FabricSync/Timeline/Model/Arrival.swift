package import FabricStore

/// How an event first reached the store; recorded once in `event.first_arrival` (DC 7.6).
///
/// Diagnostic, audit and call-history input only: notification eligibility is first placement in main after
/// the room's horizon (PN 1.7.3), and classification uses the placing transaction's evidence (PN 1.3.4), never
/// this column. An event stored again by a later writer keeps its first arrival.
package enum Arrival: Int64, PersistedCode, CaseIterable {
    /// An incremental sync response whose observation window was `continuous` and at most 120 s.
    case liveSync = 1
    /// Any other sync response (window over 120 s or `unobserved`).
    case catchUpSync = 2
    /// The skeleton or a bootstrap chunk.
    case snapshot = 3
    /// `/messages` or `/relations` pagination.
    case pagination = 4
    /// `/context` or a permalink.
    case context = 5
    /// Fetched by ID (reply target, relation target, thread root).
    case fetchedById = 6
    /// Older builds stored server search results with this code. Keep it readable.
    case serverSearch = 7
    /// A page of a `sync.notificationGapFill` intent (DC 7.4). Code 8, a repair fetch, is retired: repair no
    /// longer places events (DC 6.9).
    case notificationGapFill = 9
}
