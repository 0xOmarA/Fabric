package import Foundation

/// Measured action sizes and spacing for the composer toolbar (DESIGN 3.11.7 and 3.11.8).
nonisolated package enum ComposerToolbarMetrics {
    /// The top formatting band and its leading inset.
    package static let formattingHeight: CGFloat = 39
    /// A formatting cell's top under the box's top edge, as Slack's.
    package static let formattingCellTop: CGFloat = 7
    /// The first format's leading edge, Slack's 5 pt from the box's outer edge.
    package static let formattingLeading: CGFloat = 5
    /// Space on each side of a formatting separator.
    package static let formattingRuleGap: CGFloat = 6
    /// The tool band, including the lower edge.
    package static let height: CGFloat = 40
    /// The tools' bottom above the box's bottom edge, as Slack's.
    package static let toolsBottom: CGFloat = 7
    /// Formatting and tool icons share a 28 pt target.
    package static let cell: CGFloat = 28
    /// Space between consecutive tools.
    package static let gap: CGFloat = 4
    /// Leading space before Add, Slack's 7 pt.
    package static let leading: CGFloat = 7
    /// Space between Add and the tool after it, Slack's 2 pt; the other tools keep `gap`.
    package static let addGap: CGFloat = 2
    /// A rule between groups in the formatting bar.
    package static let rule = CGSize(width: 1, height: 20)
    /// The Paragraph menu's cell's width: Slack's 44 pt button, its pilcrow and chevron (the reference Slack, 2026-12-05).
    package static let paragraphCell: CGFloat = 44
    /// The Paragraph menu's card width, Slack's 248 pt.
    package static let paragraphMenuWidth: CGFloat = 248
    /// How far the Paragraph menu's card starts before its cell's leading edge, as Slack's does.
    package static let paragraphMenuLead: CGFloat = 12
    /// The composer uses a 32 pt wide Send action.
    package static let sendSize = CGSize(width: 32, height: 28)
    /// The visible Send plate's corner radius.
    package static let sendRadius: CGFloat = 4
    /// Space after Send inside the field edge.
    package static let sendTrailing: CGFloat = 6
    /// The Send glyph's rotated template canvas.
    package static let sendCanvas: CGFloat = 20
    /// The selected underline against the bottom of Format's glyph box, which Slack draws just inside the box.
    package static let indicatorGap: CGFloat = -0.5
    /// The selected underline's width and thickness, as Slack's.
    package static let indicatorSize = CGSize(width: 21, height: 1.5)
    /// The Send and tool glyphs' base size.
    package static let glyphSize: CGFloat = 16
}
