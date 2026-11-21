package import AppKit

/// Spacing for controls and notices above the transcript.
nonisolated package enum TranscriptOverlayMetrics {
    /// The space beside the transcript's floating banner and inside the linked-message notice.
    package static let inset: CGFloat = 16
    /// The space between a floating control and nearby content.
    package static let gap: CGFloat = 8
    /// The unread bar height, shared with the C62 jump pills.
    package static let unreadHeight: CGFloat = 28
    /// The unread bar's label and controls inset.
    static let unreadPadding: CGFloat = 12
    /// The clearance between the unread label's target and Mark as Read.
    static let unreadActionGap: CGFloat = 4
    /// The native label cell's horizontal text inset.
    static let labelInset: CGFloat = 2
    /// The C59 typing dots diameter.
    package static let typingDot: CGFloat = 4
    /// The C59 gap between the typing dots and text.
    static let typingGap: CGFloat = 6
}
