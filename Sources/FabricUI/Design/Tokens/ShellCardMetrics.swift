package import QuartzCore

/// The overlay lines of C30's measured shell card.
nonisolated package enum ShellCardMetrics {
    /// Stroke on the current keyboard selection in the People grid.
    package static let directoryFocusWidth: CGFloat = 2
    /// Line height for the attachment count next to a draft preview.
    package static let draftAttachmentHeight: CGFloat = 20
    /// Corner radius on the list attached to a reaction pill.
    static let reactionsRadius: CGFloat = 8
    /// The leading seam and free-standing top highlight are each one point.
    static let overlayLineWidth: CGFloat = 1
}
