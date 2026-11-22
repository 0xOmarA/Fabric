package import AppKit

/// Native device menu status rows use the same line and checkmark slots as their neighbouring choices.
nonisolated enum CallMenuStatusMetrics {
    /// The row's visible height.
    static let height: CGFloat = 22
    /// The checkmark's inset from the leading edge.
    static let checkInset: CGFloat = 12
    /// The visible checkmark's square.
    static let checkSide: CGFloat = 12
    /// The text aligns with AppKit menu item titles.
    static let textInset: CGFloat = 30
    /// The text field cell's own padding around the measured line.
    static let textPadding: CGFloat = 4
    /// The margin after the status text.
    static let trailingInset: CGFloat = 12
}

/// Places the native device menu below the call's painted content at either button orientation.
nonisolated package enum CallMenuPlacement {
    /// The air between the menu and the call stage.
    private static let gap: CGFloat = 4

    /// The leading edge stays below its trigger while the top clears the call's coloured band.
    package static func origin(anchor: CGRect, stage: CGRect, flipped: Bool) -> CGPoint {
        let y = flipped ? max(anchor.maxY, stage.maxY) + gap : min(anchor.minY, stage.minY) - gap
        return CGPoint(x: anchor.minX, y: y)
    }
}
