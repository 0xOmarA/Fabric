package import CoreGraphics

/// The measures of a conversation's header in the Unreads view.
nonisolated package enum UnreadGroupMetrics {
    /// The header's height.
    package static let headerHeight: CGFloat = 32
    /// The space from each side of the list.
    package static let inset: CGFloat = 12
    /// The space between the header's parts.
    package static let gap: CGFloat = 6
    /// The caret button's square.
    package static let caretSide: CGFloat = 16
    /// The conversation mark's square.
    package static let markSide: CGFloat = 12
}
