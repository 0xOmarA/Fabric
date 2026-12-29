internal import AppKit
internal import FabricComponents
package import Foundation

/// A band across the top of the message box (DESIGN.md 3.11.8), in the order they stack: the context rows Slack attaches
/// to its box (a notice, the message replied to) and the formatting bar. Uploads are no band: Slack shows them in a pill
/// above the box (`ComposerUploadPill`, `composer/020`).
nonisolated package enum ComposerFillRow: Sendable, Equatable, Comparable {
    /// The trust row wraps the full verification message at the available width.
    case trust(lines: Int)
    /// The notice row: one line, or two when its sentence wraps.
    case notice(lines: Int)
    /// The reply row: "Replying to Ava Chen" over a one-line quote.
    case reply
    /// The formatting bar, Slack's toolbar band (Aa on).
    case formatting
    /// The persistent label above the poll question.
    case pollQuestion
    /// The poll editor's band with `fields` choice fields (DESIGN C44).
    case poll(fields: Int, viewport: CGFloat? = nil)

    /// The band's height, its 1 pt rule under a context row included.
    package var height: CGFloat {
        switch self {
        case .trust(let lines): ComposerNoticeBand.height(lines: lines)
        case .notice(let lines): ComposerNoticeBand.height(lines: min(lines, 2))
        case .reply: ComposerReplyMetrics.height
        case .formatting: ComposerLayout.formattingBarHeight
        case .pollQuestion: 24
        case .poll(let fields, let viewport):
            ComposerPollChoiceList.headerHeight + (viewport ?? ComposerPollChoiceList.contentHeight(fields: fields)) + ComposerPollChoiceList.footerHeight
        }
    }

    /// Where the band stacks: trust, notice, reply, the poll editor, formatting.
    private var order: Int {
        switch self {
        case .trust: 0
        case .notice: 1
        case .reply: 2
        case .pollQuestion: 3
        case .poll: 4
        case .formatting: 5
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
nonisolated package enum ComposerLayout {
    /// The box's corner radius, Slack's 8 pt.
    package static let radius: CGFloat = ComposerFieldMetrics.radius
    /// The box's edge.
    package static let edgeWidth: CGFloat = ComposerFieldMetrics.edge
    /// The box to the card's sides: Slack's message input sits 20 pt in, 4 pt inside the messages' 16 pt gutter. A
    /// surface may set its own (`ComposerSurfaceView.sideInset`): the thread card's is on the gutter, as Slack's thread
    /// pane's is.
    package static let sideInset: CGFloat = 20
    /// The box's bottom edge above the card's bottom edge.
    package static let bottomInset: CGFloat = ComposerFieldMetrics.bottomInset
    /// The list's end above the box's top edge at the newest message.
    package static let listGap: CGFloat = ComposerFieldMetrics.listGap
    /// The strip's height: the typing line and the new-line hint under the box.
    package static let stripHeight: CGFloat = ComposerFieldMetrics.stripHeight
    /// The strip's bottom edge on the card's bottom edge, so it starts 4 pt under the box.
    package static let stripBottom: CGFloat = ComposerFieldMetrics.stripBottom
    /// One line of text, the 22.5 pt line of `composerText`.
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
    /// The formatting bar's first cell's leading edge.
    package static let formattingLeading: CGFloat = ComposerToolbarMetrics.formattingLeading
    /// A rule between groups: its width and height.
    package static let rule = ComposerToolbarMetrics.rule
    /// The space either side of a rule in the formatting bar.
    package static let formattingRuleGap: CGFloat = ComposerToolbarMetrics.formattingRuleGap
    /// The Paragraph menu's cell's width: Slack's 44 pt button.
    package static let paragraphCell: CGFloat = ComposerToolbarMetrics.paragraphCell
    /// The Paragraph menu's card width, Slack's 248 pt.
    package static let paragraphMenuWidth: CGFloat = ComposerToolbarMetrics.paragraphMenuWidth
    /// How far the Paragraph menu's card starts before its cell's leading edge.
    package static let paragraphMenuLead: CGFloat = ComposerToolbarMetrics.paragraphMenuLead
    /// The Add menu grows for longer labels and key equivalents.
    package static let addMenuWidth: CGFloat = 248
    /// How far the Add menu card's leading edge stands before the + circle's.
    package static let addMenuLead: CGFloat = ComposerToolbarMetrics.leading
    /// The Add menu's Slack glyphs' side.
    package static let addMenuGlyph: CGFloat = 20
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
    /// The × the + shows while its menu is open, drawn at Slack's size.
    package static let addMenuCloseSide: CGFloat = 16
    package static let chipHeight = ComposerAttachmentMetrics.height
    /// Between chips.
    package static let chipGap = ComposerAttachmentMetrics.gap
    /// The box's cap as a share of the card's height.
    package static let capShare: CGFloat = ComposerFieldMetrics.capShare
    /// The text lines a draft always shows, also where the cap leaves less room, so a writer can read what they send.
    package static let minimumVisibleLines = 3
    /// Slack's editor grows to this share of its window's height, less `editorAllowance`, before it scrolls.
    package static let editorShare: CGFloat = 0.6
    /// What Slack takes off the editor's share of the window.
    package static let editorAllowance: CGFloat = 80
    /// The editor's own padding above and below its text, inside Slack's limit.
    package static let editorPadding: CGFloat = 16

    /// The most text height the editor shows before it scrolls in a window `windowHeight` tall, whatever bars and chips
    /// the box carries, as Slack's editor limits itself.
    package static func textRoom(windowHeight: CGFloat) -> CGFloat {
        windowHeight * editorShare - editorAllowance - editorPadding
    }

    /// The text area's width in a box `glassWidth` wide.
    package static func textWidth(glassWidth: CGFloat) -> CGFloat {
        max(glassWidth - 2 * textInset, 0)
    }

    /// The new-line hint label's frame in the strip, for a label `width` wide (its words plus the label's padding) under a
    /// box `glassWidth` wide set in by `inset`: the words end `hintInsideSend` inside Send's trailing edge, and the
    /// label's first baseline, its font's `ascender` under its top, falls `hintBaseline` under the box; `lineHeight` is
    /// the font's ascender less its descender.
    package static func hintFrame(width: CGFloat, glassWidth: CGFloat, ascender: CGFloat, lineHeight: CGFloat, inset: CGFloat = sideInset, bottomInset: CGFloat = bottomInset) -> CGRect {
        let wordsEnd = inset + glassWidth - sendTrailing - hintInsideSend
        let stripTop = bottomInset - stripBottom - stripHeight
        let top = (hintBaseline - stripTop - ascender).rounded()
        return CGRect(x: wordsEnd + labelPadding - width, y: top, width: width, height: lineHeight.rounded(.up))
    }

    /// Send's leading edge.
    package static func sendLeading(glassWidth: CGFloat) -> CGFloat {
        glassWidth - sendTrailing - sendSize.width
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
        FileBand(rows: chipRows).height
    }

    /// Measure the visible files and the way to reach the others together.
    struct FileBand {
        let gallery: CGFloat
        let review: CGFloat
        var height: CGFloat { gallery + review }

        init(rows: Int, available: CGFloat = .greatestFiniteMagnitude) {
            let usual = ComposerAttachmentMetrics.visibleRows
            let full = ComposerAttachmentBand.visibleHeight(rows: rows) + (rows > usual ? 24 : 0)
            let visible = min(rows, full > available ? 1 : usual)
            gallery = ComposerAttachmentBand.visibleHeight(rows: visible)
            review = rows > visible ? 24 : 0
        }
    }

    /// The same text limit drives wrapping, the scroll track and the final
    /// frame. A short card can run out of space before the window cap does.
    struct EditorSpace {
        let files: FileBand
        let fixed: CGFloat
        let limit: CGFloat?

        init(fillRows: [ComposerFillRow], chipRows: Int, cardHeight: CGFloat, windowHeight: CGFloat?, line: CGFloat, inset: CGFloat) {
            let occupied = textTop(under: fillRows) + toolRowHeight
            let gaps = chipRows > 0 ? ComposerAttachmentMetrics.textGap + ComposerAttachmentMetrics.toolGap : textAboveToolRow
            let available = cardHeight - inset - occupied - gaps
            files = FileBand(rows: chipRows, available: available - max(line, CGFloat(minimumVisibleLines) * lineHeight))
            fixed = occupied + gaps + files.height
            let remaining = max(line, available - files.height)
            limit = windowHeight.map { min(textRoom(windowHeight: $0), remaining) }
        }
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
    /// the editor's own layout, so lists, code and headings count as they draw), in Slack's room for a window
    /// `windowHeight` tall or, with no window, under the 40 percent cap. The minimum editor area is three standard lines,
    /// so enlarged text can scroll before it uses up the transcript. End the viewport on a whole line even when
    /// the window cap falls partway through it.
    package static func glassHeight(
        lineBottoms: [CGFloat], fillRows: [ComposerFillRow], chipRows: Int, cardHeight: CGFloat, bodyLineHeight: CGFloat = lineHeight,
        windowHeight: CGFloat? = nil
    ) -> ComposerHeight {
        let space = EditorSpace(fillRows: fillRows, chipRows: chipRows, cardHeight: cardHeight, windowHeight: windowHeight, line: bodyLineHeight, inset: bottomInset)
        return glassHeight(lineBottoms: lineBottoms, space: space, cardHeight: cardHeight, bodyLineHeight: bodyLineHeight)
    }

    static func glassHeight(lineBottoms: [CGFloat], space: EditorSpace, cardHeight: CGFloat, bodyLineHeight: CGFloat) -> ComposerHeight {
        let room = space.limit ?? cardHeight * capShare - space.fixed
        let visible = space.limit == nil
            ? visibleTextLines(lineBottoms, room: room, bodyLineHeight: bodyLineHeight)
            : lineBottoms.prefix { $0 <= room }.count
        let bottom = visible == 0 ? lineHeight : max(lineHeight, lineBottoms[visible - 1])
        return ComposerHeight(glass: space.fixed + bottom, visibleLines: max(1, visible))
    }

    /// Both the draft and the inline editor show real, complete lines, including when the type size changes.
    static func visibleTextLines(_ bottoms: [CGFloat], room: CGFloat, bodyLineHeight: CGFloat) -> Int {
        let fitting = bottoms.prefix { $0 <= room }.count
        let floor = max(1, min(minimumVisibleLines, Int(CGFloat(minimumVisibleLines) * lineHeight / max(bodyLineHeight, lineHeight))))
        return max(fitting, min(bottoms.count, floor))
    }

    /// The space taken by the insets, bands and tools.
    static func glassHeightWithoutText(fillRows: [ComposerFillRow], chipRows: Int) -> CGFloat {
        let top = textTop(under: fillRows)
        let chips = chipBandHeight(chipRows: chipRows)
        let below = chips > 0 ? ComposerAttachmentMetrics.textGap + chips + ComposerAttachmentMetrics.toolGap : textAboveToolRow
        return top + below + toolRowHeight
    }
}

/// The box's height and the text lines it shows.
nonisolated package struct ComposerHeight: Sendable, Equatable {
    /// The box's height.
    package let glass: CGFloat
    /// The text lines shown before the text area scrolls.
    package let visibleLines: Int

    package init(glass: CGFloat, visibleLines: Int) {
        self.glass = glass
        self.visibleLines = visibleLines
    }
}
