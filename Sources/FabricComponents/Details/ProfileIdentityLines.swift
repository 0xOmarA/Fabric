package import AppKit

/// Places the identity details on the profile panel and the pushed person page (DESIGN §3.13.3).
package enum ProfileIdentityLines {
    /// The gap between a compact Settings row’s display name and canonical ID.
    package static let compactLabelGap: CGFloat = 2
    /// The gap before each visible identity line.
    private static let gap: CGFloat = 4
    /// The height of a single identity line.
    private static let lineHeight: CGFloat = 22
    /// The clock and the column that centres its neighboring presence mark.
    package static let clockSide: CGFloat = 12
    /// The visible presence mark.
    package static let presenceSide: CGFloat = 9
    /// The extra space around the presence path for its outline.
    package static let presencePathInset: CGFloat = 1
    /// The stroke of the Away mark.
    package static let awayStroke: CGFloat = 1.6
    /// The common gap after either mark (profile presence alignment in DESIGN §3.13.12).
    private static let glyphGap: CGFloat = 8

    /// The fitted text and optional mark for a visible line.
    package struct Line {
        /// The text in profile coordinates.
        package let text: CGRect
        /// The mark in profile coordinates, or a collapsed rectangle.
        package let glyph: CGRect
        /// The end of the line's full height reservation.
        package let bottom: CGFloat
    }

    /// Measures a visible line after the previous one. Marked lines share their text start.
    package static func line(after y: CGFloat, inset: CGFloat, width: CGFloat, textHeight: CGFloat, glyphSide: CGFloat = 0) -> Line {
        let top = y + gap
        let height = max(textHeight, lineHeight)
        let leading = glyphSide > 0 ? clockSide + glyphGap : 0
        return Line(
            text: CGRect(x: inset + leading, y: (top + (height - textHeight) / 2).rounded(),
                         width: max(width - leading, 0), height: textHeight),
            glyph: glyphSide > 0 ? CGRect(x: inset + (clockSide - glyphSide) / 2, y: top + (height - glyphSide) / 2,
                                          width: glyphSide, height: glyphSide) : .zero,
            bottom: top + height)
    }
}
