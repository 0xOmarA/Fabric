package import Foundation

/// Measured action sizes and spacing for the composer toolbar (DESIGN 3.11.7 and 3.11.8).
nonisolated package enum ComposerToolbarMetrics {
    /// The top formatting band and its leading inset.
    package static let formattingHeight: CGFloat = 39
    /// The first format's leading edge.
    package static let formattingLeading: CGFloat = 8
    /// Space on each side of a formatting separator.
    package static let formattingRuleGap: CGFloat = 6
    /// The tool band, including the lower edge.
    package static let height: CGFloat = 40
    /// Formatting and tool icons share a 28 pt target.
    package static let cell: CGFloat = 28
    /// Space between consecutive tools.
    package static let gap: CGFloat = 4
    /// Leading space before Add.
    package static let leading: CGFloat = 9
    /// The rule between the mention and command actions.
    package static let rule = CGSize(width: 1, height: 20)
    /// Space on each side of the rule.
    package static let ruleGap: CGFloat = 8
    /// Commands move into More when the field is narrower than this.
    package static let overflowWidth: CGFloat = 520
    /// The composer uses a 32 pt wide Send action.
    package static let sendSize = CGSize(width: 32, height: 28)
    /// The visible Send plate's corner radius.
    package static let sendRadius: CGFloat = 4
    /// Space after Send inside the field edge.
    package static let sendTrailing: CGFloat = 6
    /// The Send glyph's rotated template canvas.
    package static let sendCanvas: CGFloat = 20
    /// Space between Format's symbol and its selected underline.
    package static let indicatorGap: CGFloat = 2
    /// The Send and tool glyphs' base size.
    package static let glyphSize: CGFloat = 16
}
