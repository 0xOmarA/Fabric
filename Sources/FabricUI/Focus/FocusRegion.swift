/// The regions of the main window that F6 and ⇧F6 move keyboard focus between (DESIGN.md 3.0, 3.3.6, 3.29.8), in their
/// order: the rail, the list, its divider, the conversation card, the right card and the composer.
///
/// A region that cannot take focus now (the right card while it is closed, the list and the conversation under a locked
/// account's page, the composer of an invite) is passed over, and the cycle wraps at either end.
///
/// ```swift
/// let next = FocusRegion.next(after: .list, .forward, among: [.rail, .list, .conversation, .composer])   // .conversation
/// ```
nonisolated package enum FocusRegion: Int, Sendable, Hashable, CaseIterable {
    /// The rail of account, view and create tiles, with the space column.
    case rail
    /// The list pane.
    case list
    /// The keyboard handle of the sidebar divider.
    case sidebarDivider
    /// The conversation card: its header and transcript.
    case conversation
    /// The right card: a thread, a profile or another of its contents.
    case rightCard
    /// The conversation's composer.
    case composer

    /// The region one step in `direction` from `current` among `available`, wrapping at the ends; from no region (focus
    /// in the toolbar, or nowhere) forward starts at the first available region and backward at the last. Nil when no
    /// region is available, or when `current` is the only one.
    package static func next(after current: FocusRegion?, _ direction: FocusDirection, among available: Set<FocusRegion>) -> FocusRegion? {
        let order = allCases.filter(available.contains)
        guard !order.isEmpty else {
            return nil
        }
        guard let current else {
            return direction == .forward ? order.first : order.last
        }
        let candidates: [FocusRegion] =
            switch direction {
            case .forward: allCases.filter { $0.rawValue > current.rawValue } + allCases.filter { $0.rawValue <= current.rawValue }
            case .backward: allCases.filter { $0.rawValue < current.rawValue }.reversed() + allCases.filter { $0.rawValue >= current.rawValue }.reversed()
            }
        let next = candidates.first(where: available.contains)
        return next == current ? nil : next
    }
}
