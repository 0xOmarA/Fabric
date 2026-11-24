package import AppKit

/// The 3.25.2 docked call controls and title layout.
nonisolated package enum DockedCallMetrics {
    /// Width before the window's own width is supplied.
    package static let initialWidth: CGFloat = 800
    /// The side of the pop-out tile and the height of both controls.
    package static let controlSide: CGFloat = 36
    /// The pop-out tile's 6 pt radius.
    package static let popOutRadius: CGFloat = 6
    /// The measured width of the pop-out glyph.
    package static let popOutGlyph: CGFloat = 21
    /// The measured width of the leading headphones.
    package static let headphonesGlyph: CGFloat = 20
    /// Space at either end of the bar and between the title and controls.
    package static let inset: CGFloat = 16
    /// Space between the two end controls.
    package static let controlGap: CGFloat = 8
    /// Space between the title and its headphones.
    package static let titleGap: CGFloat = 8
    /// Minimum width for Leave.
    package static let leaveWidth: CGFloat = 72
}
