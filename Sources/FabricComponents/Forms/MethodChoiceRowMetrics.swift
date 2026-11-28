package import AppKit

/// The measures of a sheet that asks how to go on, as rows of ways (DESIGN 3.14.9's choice row; Verify This Mac,
/// 3.14.11): each row 60 pt tall with a 20 pt symbol in a 28 pt column, its title over a 13 pt line 2 pt below, and a
/// 13 pt chevron at the trailing edge.
package enum MethodChoiceRowMetrics {
    /// A row's height.
    package static let height: CGFloat = 60
    /// The leading symbol's point size.
    package static let symbolSize: CGFloat = 20
    /// The column the leading symbol sits in.
    package static let symbolColumn: CGFloat = 28
    /// The gap between the symbol, the words and the chevron, and between the sheet's sentence, card and link.
    package static let gap: CGFloat = 12
    /// The gap between a row's title and the line under it.
    package static let lineGap: CGFloat = 2
    /// The trailing chevron's point size.
    package static let chevronSize: CGFloat = 13
}

/// The small symbols Settings rows draw beside their words: an address's kind before it, a website link's mark after its
/// title (DESIGN 3.24.2, 3.24.3).
package enum SettingsRowGlyphMetrics {
    /// The symbol's point size, the height of the 15 pt text's capitals.
    package static let size: CGFloat = 13
    /// The gap between the symbol and the words.
    package static let gap: CGFloat = 6
    /// The width every kind's symbol takes before an address, so an email's and a phone's words start at one place
    /// whatever the glyph's width (V1N-5).
    package static let slot: CGFloat = 17
}
