internal import AppKit

/// The server administration sheet's geometry.
nonisolated enum AdministrationMetrics {
    /// The least room the sessions keep before everything above them scrolls with them: a device's caption and its
    /// first connection's address, activity and agent lines.
    static let leastSessionsHeight: CGFloat = 96
}
