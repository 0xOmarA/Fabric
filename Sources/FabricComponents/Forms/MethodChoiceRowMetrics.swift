package import CoreGraphics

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
