package import Foundation

/// Toolbar search geometry and opacity from DESIGN.md 3.3.2, 3.6.8.1 and C63.
nonisolated package enum ToolbarSearchMetrics {
    /// The band field's corner radius.
    package static let radius: CGFloat = 6
    /// The editor starts this far from the leading edge, before the text container's own inset.
    package static let textInset: CGFloat = 29
    /// The magnifier's inset from the leading edge before its symbol's transparent padding.
    package static let glyphInset: CGFloat = 7.5
    /// The magnifier's point size.
    package static let magnifier: CGFloat = 13.5
    /// The clear glyph's point size.
    package static let clearGlyph: CGFloat = 12
    /// The clear button's reach from the trailing edge, including its 6 pt margin.
    package static let clearReach: CGFloat = 22
    /// The square clear button's side.
    package static let clearSide: CGFloat = 16
    /// The clearance between the editable text and the clear button.
    package static let clearGap: CGFloat = 4
    /// The field's initial width before its host measures the band.
    package static let initialWidth: CGFloat = 400
    /// The placeholder and the clear glyph's opacity in the standard light band.
    package static let secondaryOpacity: CGFloat = 0.88
    /// The opaque base used to tint a glyph before applying its ink opacity.
    package static let opaqueInkOpacity: CGFloat = 1
    /// The depressed clear glyph's opacity.
    package static let pressedClearOpacity: CGFloat = 0.7
    /// The query's font size.
    package static let font: CGFloat = 13
    /// The query's font size in the panel's editor row (C63).
    package static let expandedFont: CGFloat = 15
    /// The magnifier's inset in the panel's editor row.
    package static let expandedGlyphInset: CGFloat = 8
    /// The text's inset in the panel's editor row.
    package static let expandedTextInset: CGFloat = 42
    /// The space after Clear in the panel's editor row.
    package static let expandedClearTrailing: CGFloat = 49
    /// How far the text sits below the field's middle in the panel's editor row.
    package static let expandedTextDrop: CGFloat = 2
    /// A resolved token's corner radius.
    package static let tokenRadius: CGFloat = 3
    /// The resolved token's reach past the text at each end.
    package static let tokenPadding: CGFloat = 2
    /// The editor and idle layout's line fragment padding.
    package static let textPadding: CGFloat = 2
}
