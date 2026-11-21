package import Foundation

/// The conversation composer's measured box and native editor insets (DESIGN 3.11.2, 3.11.3 and C55).
nonisolated package enum ComposerFieldMetrics {
    /// The visible corner radius of the field and inline editor.
    package static let radius: CGFloat = 8
    /// The outline drawn inside the field.
    package static let edge: CGFloat = 1
    /// The halo outside the outline when the editor receives keyboard focus.
    package static let halo: CGFloat = 4
    /// The glass container's spacing.
    package static let glassSpacing: CGFloat = 10
    /// Leading and trailing space around the editor.
    package static let textInset: CGFloat = 13
    /// Text inset from the top when there are no context rows.
    package static let textTop: CGFloat = 9
    /// Text inset from the bottom of the last context row.
    package static let textUnderBand: CGFloat = 8
    /// Editor and placeholder line height.
    package static let lineHeight: CGFloat = 22
    /// AppKit's label inset on both sides of the placeholder.
    package static let placeholderInset: CGFloat = 2
}
