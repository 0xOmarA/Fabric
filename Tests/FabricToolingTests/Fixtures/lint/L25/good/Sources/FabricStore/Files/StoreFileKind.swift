/// The SQLite files of a data root.
package enum StoreFileKind: Sendable, Hashable, CaseIterable {
    /// The fenced account store.
    case accountStore
    /// The command inbox.
    case inbox
    /// The account registry.
    case registry
    /// The agent's status rows.
    case agentStatus
    /// The app's UI state.
    case uiState
}
