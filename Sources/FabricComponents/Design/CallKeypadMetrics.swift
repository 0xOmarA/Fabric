internal import AppKit

/// The measured keypad placement (DESIGN 3.25.5).
nonisolated enum CallKeypadMetrics {
    /// The measured side of a digit.
    static let keySide: CGFloat = 52
    /// The measured gap between digits.
    static let gap: CGFloat = 10
    /// The measured inset on all four sides.
    static let inset: CGFloat = 15
    /// Three keys fit across the card.
    static let columns = 3
}
