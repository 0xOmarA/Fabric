package import CoreGraphics

/// Aligns the reading columns of workspace result lists and notification feeds.
nonisolated package enum WorkspaceCollectionMetrics {
    /// Shared logical edge of a heading, a control row and its first card.
    package static let inset: CGFloat = 16
    /// Maximum width of an excerpt with a source and optional actions.
    package static let detailedWidth: CGFloat = 720
    /// Maximum width of an inline row with identity, excerpt and metadata.
    package static let denseWidth: CGFloat = 840
}
