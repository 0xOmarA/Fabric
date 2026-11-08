package import CoreGraphics

/// The composer's two layouts (DESIGN.md 3.11.4): one 44 pt row (+, text, tools, Send) or two rows (the text on top,
/// the tool row below).
nonisolated package enum ComposerRows: Sendable, Equatable {
    /// +, the text, the tools and Send in one 44 pt row.
    case one
    /// The fill rows, the text and the chip band above a 40 pt tool row.
    case two
}

/// A row that fills the top of the composer's glass (DESIGN.md 3.11.8), in the order they stack.
nonisolated package enum ComposerFillRow: Sendable, Equatable, Comparable {
    /// The notice row: 28 pt, or 44 pt when its sentence wraps to a second line.
    case notice(lines: Int)
    /// The upload row, 28 pt.
    case upload
    /// The reply row, 44 pt.
    case reply
    /// The formatting row, 32 pt.
    case formatting

    /// The row's height.
    package var height: CGFloat {
        switch self {
        case .notice(let lines): lines > 1 ? 44 : 28
        case .upload: 28
        case .reply: 44
        case .formatting: 32
        }
    }

    /// Where the row stacks: notice, upload, reply, formatting.
    private var order: Int {
        switch self {
        case .notice: 0
        case .upload: 1
        case .reply: 2
        case .formatting: 3
        }
    }

    /// Rows compare by where they stack.
    package static func < (lhs: ComposerFillRow, rhs: ComposerFillRow) -> Bool {
        lhs.order < rhs.order
    }
}

/// What decides the composer's layout (DESIGN.md 3.11.4).
nonisolated package struct ComposerLayoutInput: Sendable, Equatable {
    /// The card's width.
    package var cardWidth: CGFloat
    /// Whether the field holds no text.
    package var isEmpty: Bool
    /// Whether the text no longer fits the one-row text area or holds a line break.
    package var outgrowsOneRow: Bool
    /// The fill rows present.
    package var fillRows: [ComposerFillRow]
    /// How many attachment chips wait.
    package var chips: Int
    /// Whether Aa is on.
    package var formattingShown: Bool

    /// An input from its parts.
    package init(cardWidth: CGFloat, isEmpty: Bool, outgrowsOneRow: Bool, fillRows: [ComposerFillRow] = [], chips: Int = 0, formattingShown: Bool = false) {
        self.cardWidth = cardWidth
        self.isEmpty = isEmpty
        self.outgrowsOneRow = outgrowsOneRow
        self.fillRows = fillRows
        self.chips = chips
        self.formattingShown = formattingShown
    }
}

/// The composer's metrics and layout rules (DESIGN.md 3.11.2 and 3.11.4), from the tokens of 2.3 to 2.5.
///
/// ```swift
/// let rows = ComposerLayout.rows(for: input, after: shown)
/// let height = ComposerLayout.glassHeight(rows: rows, lines: 3, fillRows: [.reply], chipRows: 0, cardHeight: 700)
/// ```
nonisolated package enum ComposerLayout {
    /// A card narrower than this always uses two rows.
    package static let narrowCard: CGFloat = 480
    /// The glass's height in one row.
    package static let oneRowHeight: CGFloat = 44
    /// The tool row's height in two rows.
    package static let toolRowHeight: CGFloat = 40
    /// One line of composer text.
    package static let lineHeight: CGFloat = 21
    /// The glass's corner radius.
    package static let radius: CGFloat = 14
    /// The glass to the card's sides.
    package static let sideInset: CGFloat = 16
    /// The glass's bottom edge above the card's bottom edge.
    package static let bottomInset: CGFloat = 28
    /// The list's end above the glass's top edge at the newest message.
    package static let listGap: CGFloat = 10
    /// The strip's height.
    package static let stripHeight: CGFloat = 18
    /// The strip's bottom edge above the card's bottom edge.
    package static let stripBottom: CGFloat = 6
    /// The strip's text inside the card's edges, in line with + and Send.
    package static let stripInset: CGFloat = 24
    /// The + circle's side.
    package static let plusSide: CGFloat = 28
    /// + and Send from the glass's edges.
    package static let edgeInset: CGFloat = 8
    /// A tool cell's side; the cells have no gap.
    package static let toolCell: CGFloat = 30
    /// The tools: Aa, Emoji, Mention, Commands.
    package static let toolCount = 4
    /// Send's size.
    package static let sendSize = CGSize(width: 40, height: 28)
    /// The hairline's size, and its gap to the last tool and to Send.
    package static let hairline = CGSize(width: 1, height: 18)
    /// The hairline's gap to the last tool and to Send.
    package static let hairlineGap: CGFloat = 6
    /// The text after the + circle in one row.
    package static let textAfterPlus: CGFloat = 10
    /// The text before the first tool in one row.
    package static let textBeforeTools: CGFloat = 8
    /// The text's insets in two rows: sides and top.
    package static let textInset: CGFloat = 12
    /// The text's top under the last fill row.
    package static let textUnderFillRow: CGFloat = 8
    /// The last text line above the tool row.
    package static let textAboveToolRow: CGFloat = 11
    /// The last text line above the chip band, and the chip band above the tool row.
    package static let textAboveChips: CGFloat = 8
    /// Fill rows from the glass's top and sides, and between each other.
    package static let fillInset: CGFloat = 6
    /// A chip's height.
    package static let chipHeight: CGFloat = 60
    /// Between chips.
    package static let chipGap: CGFloat = 8
    /// Chip rows visible before the band scrolls.
    package static let visibleChipRows = 2
    /// The glass's cap as a share of the card's height.
    package static let capShare: CGFloat = 0.4

    /// The layout `input` gives when `shown` is on screen: two rows when the card is narrow or any trigger holds, and
    /// back to one row only when no trigger holds and the field is empty, so text that wrapped keeps two rows while
    /// the user types and the layout never flips back and forth at the wrap point.
    package static func rows(for input: ComposerLayoutInput, after shown: ComposerRows) -> ComposerRows {
        if input.cardWidth < narrowCard || input.outgrowsOneRow || !input.fillRows.isEmpty || input.chips > 0 || input.formattingShown {
            return .two
        }
        if shown == .two, !input.isEmpty {
            return .two
        }
        return .one
    }

    /// The one-row text area's width in a glass `glassWidth` wide: from 10 pt after the + circle to 8 pt before the
    /// first tool.
    package static func oneRowTextWidth(glassWidth: CGFloat) -> CGFloat {
        max(toolsLeading(glassWidth: glassWidth) - textBeforeTools - (edgeInset + plusSide + textAfterPlus), 0)
    }

    /// The two-row text area's width in a glass `glassWidth` wide: 12 pt from each side.
    package static func twoRowTextWidth(glassWidth: CGFloat) -> CGFloat {
        max(glassWidth - 2 * textInset, 0)
    }

    /// Send's leading edge: 8 pt from the glass's trailing edge.
    package static func sendLeading(glassWidth: CGFloat) -> CGFloat {
        glassWidth - edgeInset - sendSize.width
    }

    /// The hairline's leading edge: 6 pt before Send.
    package static func hairlineLeading(glassWidth: CGFloat) -> CGFloat {
        sendLeading(glassWidth: glassWidth) - hairlineGap - hairline.width
    }

    /// The first tool's leading edge: the cells end 6 pt before the hairline.
    package static func toolsLeading(glassWidth: CGFloat) -> CGFloat {
        hairlineLeading(glassWidth: glassWidth) - hairlineGap - CGFloat(toolCount) * toolCell
    }

    /// The height of the fill rows' block, from the glass's top to the last row's bottom; zero with none.
    package static func fillBlockHeight(_ rows: [ComposerFillRow]) -> CGFloat {
        guard !rows.isEmpty else {
            return 0
        }
        return fillInset + rows.reduce(0) { $0 + $1.height } + CGFloat(rows.count - 1) * fillInset
    }

    /// The chip band's height for `chipRows` rows of chips, at most two rows visible.
    package static func chipBandHeight(chipRows: Int) -> CGFloat {
        let visible = min(chipRows, visibleChipRows)
        guard visible > 0 else {
            return 0
        }
        return CGFloat(visible) * chipHeight + CGFloat(visible - 1) * chipGap
    }

    /// The glass's height and how many text lines show without scrolling: 44 pt in one row; in two rows the fill
    /// rows, the text, the chip band and the 40 pt tool row, capped at 40 percent of `cardHeight`. The cap never cuts
    /// the text below one full line: with many fill rows the glass grows past it instead.
    package static func glassHeight(rows: ComposerRows, lines: Int, fillRows: [ComposerFillRow], chipRows: Int, cardHeight: CGFloat) -> ComposerHeight {
        guard rows == .two else {
            return ComposerHeight(glass: oneRowHeight, visibleLines: 1)
        }
        let lines = max(lines, 1)
        let fills = fillBlockHeight(fillRows)
        let top = fills > 0 ? fills + textUnderFillRow : textInset
        let chips = chipBandHeight(chipRows: chipRows)
        let below = chips > 0 ? textAboveChips + chips + textAboveChips : textAboveToolRow
        let fixed = top + below + toolRowHeight
        let cap = cardHeight * capShare
        let fitting = Int(((cap - fixed) / lineHeight).rounded(.down))
        let visible = min(lines, max(fitting, 1))
        return ComposerHeight(glass: fixed + CGFloat(visible) * lineHeight, visibleLines: visible)
    }
}

/// The glass's height and the text lines it shows.
nonisolated package struct ComposerHeight: Sendable, Equatable {
    /// The glass's height.
    package let glass: CGFloat
    /// The text lines shown before the text area scrolls.
    package let visibleLines: Int

    /// A height from its parts.
    package init(glass: CGFloat, visibleLines: Int) {
        self.glass = glass
        self.visibleLines = visibleLines
    }
}
