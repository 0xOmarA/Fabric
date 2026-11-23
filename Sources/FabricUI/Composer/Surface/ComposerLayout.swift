internal import AppKit
internal import FabricComponents
package import Foundation
internal import FabricComponents

/// A band across the top of the message box (DESIGN.md 3.11.8), in the order they stack: the context rows Slack attaches
/// to its box (a notice, the message replied to) and the formatting bar. Uploads are no band: Slack shows them in a pill
/// above the box (`ComposerUploadPill`, `composer/020`).
nonisolated package enum ComposerFillRow: Sendable, Equatable, Comparable {
    /// The trust row: what the conversation says about the trust of the people in it: one line for the closable line about
    /// devices their owners have not verified, else two or three.
    case trust(lines: Int)
    /// The notice row: one line, or two when its sentence wraps.
    case notice(lines: Int)
    /// The reply row: "Replying to Ava Chen" over a one-line quote.
    case reply
    /// The formatting bar, Slack's toolbar band (Aa on).
    case formatting
    /// The poll editor's band with `fields` choice fields (DESIGN C44).
    case poll(fields: Int, viewport: CGFloat? = nil)

    /// The band's height, its 1 pt rule under a context row included.
    package var height: CGFloat {
        switch self {
        case .trust(let lines): ComposerNoticeBand.height(lines: min(lines, 3))
        case .notice(let lines): ComposerNoticeBand.height(lines: min(lines, 2))
        case .reply: ComposerReplyMetrics.height
        case .formatting: ComposerLayout.formattingBarHeight
        case .poll(let fields, let viewport):
            ComposerPollChoiceList.headerHeight + (viewport ?? ComposerPollChoiceList.contentHeight(fields: fields)) + ComposerPollChoiceList.footerHeight
        }
    }

    /// Whether the band is a context row, drawn with a rule under it; the formatting bar runs into the field as Slack's
    /// does, with no rule.
    package var isContext: Bool {
        self != .formatting
    }

    /// Where the band stacks: trust, notice, reply, the poll editor, formatting.
    private var order: Int {
        switch self {
        case .trust: 0
        case .notice: 1
        case .reply: 2
        case .poll: 3
        case .formatting: 4
        }
    }

    /// Bands compare by where they stack.
    package static func < (lhs: ComposerFillRow, rhs: ComposerFillRow) -> Bool {
        lhs.order < rhs.order
    }
}

/// The message box's metrics (DESIGN.md 3.11.2), measured from Slack's own composer at 1x (`composer/018`, `composer/039`
/// and the owner's `02-dm-composer-dark`): a rounded rectangle with a 1 pt edge; the formatting bar on top; the text with
/// 8 pt above and 9 pt below; the tool row at the bottom with + first, then Aa, Emoji and Mention, a rule, Commands, and
/// Send at the far right.
///
/// ```swift
/// let height = ComposerLayout.glassHeight(lines: 3, fillRows: [.formatting], chipRows: 0, cardHeight: 700)
/// ```
nonisolated package enum ComposerLayout {
    /// The box's corner radius, Slack's 8 pt.
    package static let radius: CGFloat = ComposerFieldMetrics.radius
    /// The box's edge.
    package static let edgeWidth: CGFloat = ComposerFieldMetrics.edge
    /// The box to the card's sides: in line with the messages' avatars, as Slack aligns its box.
    package static let sideInset: CGFloat = TimelineRowMetrics.leadingInset
    /// The box's bottom edge above the card's bottom edge.
    package static let bottomInset: CGFloat = ComposerFieldMetrics.bottomInset
    /// The list's end above the box's top edge at the newest message.
    package static let listGap: CGFloat = ComposerFieldMetrics.listGap
    /// The strip's height: the typing line and the new-line hint under the box.
    package static let stripHeight: CGFloat = ComposerFieldMetrics.stripHeight
    /// The strip's bottom edge on the card's bottom edge, so it starts 4 pt under the box.
    package static let stripBottom: CGFloat = ComposerFieldMetrics.stripBottom
    /// One line of text, the 22 pt line of `composerText`.
    package static let lineHeight: CGFloat = ComposerFieldMetrics.lineHeight
    /// The text from the box's top edge with no band above it.
    package static let textTop: CGFloat = ComposerFieldMetrics.textTop
    /// The text under the last band.
    package static let textUnderBand: CGFloat = ComposerFieldMetrics.textUnderBand
    /// The last text line above the tool row.
    package static let textAboveToolRow: CGFloat = ComposerFieldMetrics.textAboveTools
    /// The text from the box's leading and trailing edges.
    package static let textInset: CGFloat = ComposerFieldMetrics.textInset
    /// The formatting bar's height from the box's top edge: Slack's 38 pt band under the 1 pt edge.
    package static let formattingBarHeight: CGFloat = ComposerToolbarMetrics.formattingHeight
    /// The tool row at the bottom of the box, the bottom edge included.
    package static let toolRowHeight: CGFloat = ComposerToolbarMetrics.height
    /// A tool's or a formatting cell's side.
    package static let cell: CGFloat = ComposerToolbarMetrics.cell
    /// Between cells of one group.
    package static let cellGap: CGFloat = ComposerToolbarMetrics.gap
    /// The + circle's leading edge.
    package static let plusLeading: CGFloat = ComposerToolbarMetrics.leading
    /// The formatting bar's first cell's leading edge.
    package static let formattingLeading: CGFloat = ComposerToolbarMetrics.formattingLeading
    /// A rule between groups: its width and height.
    package static let rule = ComposerToolbarMetrics.rule
    /// The space either side of a rule in the tool row.
    package static let toolRuleGap: CGFloat = ComposerToolbarMetrics.ruleGap
    /// The space either side of a rule in the formatting bar.
    package static let formattingRuleGap: CGFloat = ComposerToolbarMetrics.formattingRuleGap
    /// Send: Slack's send half of its split button.
    package static let sendSize = ComposerToolbarMetrics.sendSize
    /// Send's trailing edge from the box's trailing edge.
    package static let sendTrailing: CGFloat = ComposerToolbarMetrics.sendTrailing
    /// The new-line hint's words end this far inside Send's trailing edge, so their ink ends 1.5 pt inside it (Slack's).
    package static let hintInsideSend: CGFloat = ComposerFieldMetrics.hintInsideSend
    /// The new-line hint's baseline under the box's bottom edge (Slack's).
    package static let hintBaseline: CGFloat = ComposerFieldMetrics.hintBaseline
    /// A label draws its words this far inside its frame's leading and trailing edges.
    package static let labelPadding: CGFloat = ComposerFieldMetrics.placeholderInset
    /// The last text line above the chip band, and the chip band above the tool row.
    package static let textAboveChips = ComposerAttachmentMetrics.gap
    /// A chip's height.
    package static let chipHeight = ComposerAttachmentMetrics.height
    /// Between chips.
    package static let chipGap = ComposerAttachmentMetrics.gap
    /// Chip rows visible before the band scrolls.
    package static let visibleChipRows = ComposerAttachmentMetrics.visibleRows
    /// The box's cap as a share of the card's height.
    package static let capShare: CGFloat = ComposerFieldMetrics.capShare
    /// The text lines a draft always shows, also where the cap leaves less room, so a writer can read what they send.
    package static let minimumVisibleLines = 3

    /// The text area's width in a box `glassWidth` wide.
    package static func textWidth(glassWidth: CGFloat) -> CGFloat {
        max(glassWidth - 2 * textInset, 0)
    }

    /// The new-line hint label's frame in the strip, for a label `width` wide (its words plus the label's padding) under a
    /// box `glassWidth` wide set in by `sideInset`: the words end `hintInsideSend` inside Send's trailing edge, and the
    /// label's first baseline, its font's `ascender` under its top, falls `hintBaseline` under the box; `lineHeight` is
    /// the font's ascender less its descender.
    package static func hintFrame(width: CGFloat, glassWidth: CGFloat, ascender: CGFloat, lineHeight: CGFloat) -> CGRect {
        let wordsEnd = sideInset + glassWidth - sendTrailing - hintInsideSend
        let stripTop = bottomInset - stripBottom - stripHeight
        let top = (hintBaseline - stripTop - ascender).rounded()
        return CGRect(x: wordsEnd + labelPadding - width, y: top, width: width, height: lineHeight.rounded(.up))
    }

    /// Send's leading edge.
    package static func sendLeading(glassWidth: CGFloat) -> CGFloat {
        glassWidth - sendTrailing - sendSize.width
    }

    /// The box's width under which the tool row folds Commands into an overflow "⋯" cell, as Slack's narrow boxes do (the
    /// thread pane's and a narrow channel's, `composer/017`, `018` and the 2026 gallery's channel at about 450 pt), while a
    /// box about 580 pt wide keeps its full row.
    package static let toolOverflowWidth: CGFloat = ComposerToolbarMetrics.overflowWidth

    /// Whether a box `glassWidth` wide folds Commands into the overflow cell.
    package static func toolsOverflow(glassWidth: CGFloat) -> Bool {
        glassWidth < toolOverflowWidth
    }

    /// The leading edges of the tool row's cells and rules: +, Aa, Emoji, Mention, then a rule and Commands; or, in a box
    /// that `overflowing` folds them, the "⋯" cell right after Mention with no rule, as Slack draws `+ Aa ☺ @ ⋯`. `rules`
    /// holds the rules' leading edges.
    package static func toolCells(overflowing: Bool = false) -> (cells: [CGFloat], rules: [CGFloat]) {
        cells(count: 5, groupStarts: overflowing ? [] : [4], leading: plusLeading, ruleGap: toolRuleGap)
    }

    /// The leading edges of `count` cells `width` wide starting at `leading`, `gap` apart, with a rule `ruleGap` either
    /// side before each cell index in `groupStarts`.
    package static func cells(
        count: Int, groupStarts: Set<Int>, leading: CGFloat, ruleGap: CGFloat, width: CGFloat = cell, gap: CGFloat = cellGap
    ) -> (cells: [CGFloat], rules: [CGFloat]) {
        ComposerActionStrip.positions(count: count, groupStarts: groupStarts, leading: leading, ruleGap: ruleGap, width: width, gap: gap)
    }

    /// The height of the bands' block, from the box's top edge to the last band's bottom; zero with none.
    package static func bandBlockHeight(_ rows: [ComposerFillRow]) -> CGFloat {
        rows.reduce(0) { $0 + $1.height }
    }

    /// The text's top edge under `rows`.
    package static func textTop(under rows: [ComposerFillRow]) -> CGFloat {
        rows.isEmpty ? textTop : bandBlockHeight(rows) + textUnderBand
    }

    /// The chip band's height for `chipRows` rows of chips, at most two rows visible.
    package static func chipBandHeight(chipRows: Int) -> CGFloat {
        ComposerAttachmentBand.visibleHeight(rows: chipRows)
    }

    /// The box's height and how many text lines show without scrolling: the bands, the text, the chip band and the tool
    /// row, capped at 40 percent of `cardHeight`. The cap never cuts the text below `minimumVisibleLines` full lines (A117:
    /// at the minimum window a long draft showed one line): with many bands or a short card the box grows past it.
    package static func glassHeight(lines: Int, fillRows: [ComposerFillRow], chipRows: Int, cardHeight: CGFloat) -> ComposerHeight {
        let lines = max(lines, 1)
        let fixed = glassHeightWithoutText(fillRows: fillRows, chipRows: chipRows)
        let cap = cardHeight * capShare
        let fitting = Int(((cap - fixed) / lineHeight).rounded(.down))
        let visible = min(lines, max(fitting, minimumVisibleLines))
        return ComposerHeight(glass: fixed + CGFloat(visible) * lineHeight, visibleLines: visible)
    }

    /// The box's height and how many lines of the editor show, for text whose laid-out lines end at `lineBottoms` (from
    /// the editor's own layout, so lists, code and headings count as they draw). As many whole lines as fit under the 40
    /// percent cap, never fewer than `minimumVisibleLines`; the text area ends at the last shown line's bottom, so the
    /// next line never shows as a slice (A118), and one line keeps Slack's 22 pt.
    package static func glassHeight(lineBottoms: [CGFloat], fillRows: [ComposerFillRow], chipRows: Int, cardHeight: CGFloat) -> ComposerHeight {
        let fixed = glassHeightWithoutText(fillRows: fillRows, chipRows: chipRows)
        guard !lineBottoms.isEmpty else {
            return ComposerHeight(glass: fixed + lineHeight, visibleLines: 1)
        }
        let room = cardHeight * capShare - fixed
        let fitting = lineBottoms.prefix { $0 <= room }.count
        let visible = max(fitting, min(lineBottoms.count, minimumVisibleLines))
        return ComposerHeight(glass: fixed + max(lineHeight, lineBottoms[visible - 1]), visibleLines: visible)
    }

    /// The space taken by the insets, bands and tools.
    static func glassHeightWithoutText(fillRows: [ComposerFillRow], chipRows: Int) -> CGFloat {
        let top = textTop(under: fillRows)
        let chips = chipBandHeight(chipRows: chipRows)
        let below = chips > 0 ? textAboveChips + chips + textAboveChips : textAboveToolRow
        return top + below + toolRowHeight
    }
}

/// The box's height and the text lines it shows.
nonisolated package struct ComposerHeight: Sendable, Equatable {
    /// The box's height.
    package let glass: CGFloat
    /// The text lines shown before the text area scrolls.
    package let visibleLines: Int

    /// A height from its parts.
    package init(glass: CGFloat, visibleLines: Int) {
        self.glass = glass
        self.visibleLines = visibleLines
    }
}
