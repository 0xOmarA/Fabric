package import AppKit
internal import FabricComponents
internal import FabricRichText

/// What the composer draws round its text so each block looks as the sent message will (DESIGN.md 3.11.8, the owner's
/// report of 2026-11-18): a list item's bullet or number in the indent before it, a quote's bar beside its lines, a code
/// block's box behind all its lines across the field's width, inline code's chip behind its run. None of these is a
/// character of the text, so the text stays exactly what is sent; they come from the paragraphs' blocks alone.
///
/// The marks are computed from the lines (`ComposerBlockLine`) and drawn in the view's coordinates; the same values
/// are what VoiceOver reads (`ComposerTextView+Blocks`), so what is drawn and what is said can never disagree.
nonisolated struct ComposerBlockMarks: Equatable {
    /// Each line's place in its block, in text order, the empty last line included.
    let lines: [ComposerBlockLine]

    /// The marks of `lines`: the paragraph of each line and its text range. A list item's depth is held to one more
    /// than the item before it, as the serializer nests them, so what is numbered is what is sent.
    init(lines: [(range: NSRange, paragraph: ComposerParagraph?)]) {
        var counted: [(depth: Int, position: Int, group: Int, marker: String)?] = []
        var levels: [ListLevel] = []
        var groupSizes: [Int: Int] = [:]
        var nextGroup = 0
        var previousDepth = -1
        var previousQuoted = false
        for line in lines {
            guard let paragraph = line.paragraph, paragraph.block.isListItem else {
                levels.removeAll()
                previousDepth = -1
                counted.append(nil)
                continue
            }
            if paragraph.quoted != previousQuoted {
                levels.removeAll()
                previousDepth = -1
                previousQuoted = paragraph.quoted
            }
            let depth = min(paragraph.depth, previousDepth + 1)
            previousDepth = depth
            levels.removeAll { $0.depth > depth }
            if let last = levels.last, last.depth == depth, last.block.isSameKind(as: paragraph.block) {
                levels[levels.count - 1].count += 1
            } else {
                levels.removeAll { $0.depth >= depth }
                levels.append(ListLevel(depth: depth, block: paragraph.block, count: 1, group: nextGroup))
                nextGroup += 1
            }
            let level = levels[levels.count - 1]
            groupSizes[level.group, default: 0] += 1
            let marker: String =
                switch level.block {
                case .numberedItem(let start): Self.number(start.number(at: level.count - 1), depth: depth)
                case .bulletedItem, .quote, .codeBlock, .heading, .divider: Self.bullet(depth: depth)
                }
            counted.append((depth, level.count, level.group, marker))
        }
        self.lines = lines.enumerated().map { index, line in
            let kind = line.paragraph
            let sameAsBefore = index > 0 && Self.sameBlock(lines[index - 1].paragraph, kind)
            let sameAsAfter = index + 1 < lines.count && Self.sameBlock(lines[index + 1].paragraph, kind)
            let list = counted[index].map { item in
                ComposerListPlace(marker: item.marker, depth: item.depth, position: item.position, count: groupSizes[item.group] ?? item.position)
            }
            return ComposerBlockLine(range: line.range, paragraph: line.paragraph, list: list, startsBlock: !sameAsBefore, endsBlock: !sameAsAfter)
        }
    }

    /// The line holding `location`.
    func line(at location: Int) -> ComposerBlockLine? {
        lines.last { $0.range.location <= location }
    }

    /// A list item's bullet at `depth` (0 for a top-level list), the message list's: a disc, a circle, a square, then
    /// the disc again, as Slack cycles them.
    static func bullet(depth: Int) -> String {
        switch max(depth, 0) % 3 {
        case 0: "\u{2022}"
        case 1: "\u{25E6}"
        default: "\u{25AA}"
        }
    }

    /// A numbered item's marker at `depth` (0 for a top-level list): numbers, then letters, then roman numerals, as the
    /// message list and Slack cycle them.
    static func number(_ value: Int, depth: Int) -> String {
        switch max(depth, 0) % 3 {
        case 0: "\(value)."
        case 1: letters(value) + "."
        default: roman(value) + "."
        }
    }

    /// `value` as lower-case letters: a to z, then aa.
    private static func letters(_ value: Int) -> String {
        var value = max(value, 1)
        var result = ""
        while value > 0 {
            value -= 1
            result = String(UnicodeScalar(UInt8(97 + value % 26))) + result
            value /= 26
        }
        return result
    }

    /// `value` as lower-case roman numerals, or digits past what they write.
    private static func roman(_ value: Int) -> String {
        guard (1...3999).contains(value) else { return "\(value)" }
        let table: [(Int, String)] = [
            (1000, "m"), (900, "cm"), (500, "d"), (400, "cd"), (100, "c"), (90, "xc"), (50, "l"), (40, "xl"), (10, "x"), (9, "ix"), (5, "v"),
            (4, "iv"), (1, "i"),
        ]
        var rest = value
        return table.reduce(into: "") { result, entry in
            while rest >= entry.0 {
                result += entry.1
                rest -= entry.0
            }
        }
    }

    /// Whether two lines draw as one block: quotes with quotes, code with code, list items with list items, each in or
    /// out of a quote alike.
    private static func sameBlock(_ lhs: ComposerParagraph?, _ rhs: ComposerParagraph?) -> Bool {
        guard let lhs, let rhs, lhs.quoted == rhs.quoted else {
            return false
        }
        if lhs.block.isListItem, rhs.block.isListItem {
            return true
        }
        return lhs.block.isSameKind(as: rhs.block)
    }

    /// One level of the lists being counted.
    private struct ListLevel {
        /// Its depth.
        let depth: Int
        /// Its kind.
        let block: ComposerBlock
        /// The items counted so far.
        var count: Int
        /// Which list it is, for counting its items.
        let group: Int
    }
}

/// One line as the block marks see it.
nonisolated struct ComposerBlockLine: Equatable {
    /// Its text range, without its separator.
    let range: NSRange
    /// Its block and depth; nil for a plain line.
    let paragraph: ComposerParagraph?
    /// Its place in its list, for a list item.
    let list: ComposerListPlace?
    /// Whether no line of its block comes before it.
    let startsBlock: Bool
    /// Whether no line of its block comes after it.
    let endsBlock: Bool
}

/// A list item's place in its list.
nonisolated struct ComposerListPlace: Equatable {
    /// What is drawn before it: "1.", "2.", a bullet.
    let marker: String
    /// Its depth, 0 at the top level.
    let depth: Int
    /// Its position among the items of its own list, from 1.
    let position: Int
    /// How many items its list has.
    let count: Int
}

/// The composer's marks laid out over the view's TextKit 2 layout and drawn.
@MainActor
enum ComposerMarkPainter {
    /// One laid-out row of text: where it is and which text offset it starts at.
    private struct Row {
        /// Its top in the view.
        let minY: CGFloat
        /// Its bottom in the view.
        let maxY: CGFloat
        /// The text offset of its first character (the end of the text for the empty last line).
        let start: Int
    }

    /// The marks of `view`'s text, laid out: one per list item, one bar per run of quote lines, one box per run of code
    /// lines, one chip per stretch of inline code on each row.
    static func marks(of view: ComposerTextView, blocks: ComposerBlockMarks) -> [ComposerDrawnMark] {
        guard let layout = view.textLayoutManager, let content = view.textContentStorage else {
            return []
        }
        let origin = view.textContainerOrigin
        let typography = view.typography
        var rows: [Row] = []
        let emptyLast = view.emptyLastLineSpacing
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout, .ensuresExtraLineFragment]) { fragment in
            let start = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            let frame = fragment.layoutFragmentFrame
            let lines = fragment.textLineFragments
            // The space an empty last line in this fragment keeps above it, which is not its row's.
            let spacing = (fragment.textElement as? NSTextParagraph).flatMap { paragraph in
                paragraph.attributedString.length > 0
                    ? paragraph.attributedString.rulerAttributes(in: NSRange(location: 0, length: 1))[.paragraphStyle] as? NSParagraphStyle : nil
            }?.paragraphSpacing ?? 0
            // Each row reaches down to the next row of its fragment, the last to the fragment's foot: a line's own
            // typographic bounds leave out the room its paragraph's fixed line height adds.
            for (index, line) in lines.enumerated() {
                let top = frame.minY + line.typographicBounds.minY
                let nextEmpty = index + 2 == lines.count && lines[index + 1].characterRange.length == 0
                let bottom = index + 1 < lines.count
                    ? frame.minY + lines[index + 1].typographicBounds.minY - (nextEmpty ? spacing : 0)
                    : frame.maxY + ComposerTextView.trailingSpacing(of: fragment, emptyLastLine: emptyLast)
                rows.append(Row(minY: top + origin.y, maxY: max(bottom, top + line.typographicBounds.height) + origin.y, start: start + line.characterRange.location))
            }
            return true
        }
        let left = origin.x
        let right = view.bounds.width - origin.x
        var rowsOfLine = Array(repeating: [Row](), count: blocks.lines.count)
        var lineIndex = 0
        for row in rows {
            while lineIndex + 1 < blocks.lines.count, blocks.lines[lineIndex + 1].range.location <= row.start {
                lineIndex += 1
            }
            if rowsOfLine.indices.contains(lineIndex) {
                rowsOfLine[lineIndex].append(row)
            }
        }
        var marks: [ComposerDrawnMark] = []
        var openBox: CGFloat?
        var quoteTops: [CGFloat] = []
        for (index, line) in blocks.lines.enumerated() {
            let lineRows = rowsOfLine[index]
            // A code box, and any bar beside it, reaches into the padding its first and last lines keep.
            let code = line.paragraph?.block.isSameKind(as: .codeBlock(.unspecified)) == true
            let lineTop = lineRows.map(\.minY).min() ?? (rows.last?.maxY ?? origin.y)
            let top = lineTop - (code && line.startsBlock ? typography.codePadding : 0)
            let bottom = (lineRows.map(\.maxY).max() ?? (lineTop + typography.lineHeight(of: line.paragraph?.block)))
                + (code && line.endsBlock ? typography.codeBoxBelow : 0)
            let inset = line.paragraph?.quoted == true ? typography.quotedCodeBox : 0
            let nextTop = rowsOfLine.indices.contains(index + 1) ? rowsOfLine[index + 1].first?.minY : nil
            // A quote's bars run beside its own lines and the list items and code lines inside it.
            let levels = line.paragraph?.quoteLevels ?? 0
            while quoteTops.count < levels { quoteTops.append(top) }
            let nextLevels = blocks.lines.indices.contains(index + 1) ? blocks.lines[index + 1].paragraph?.quoteLevels ?? 0 : 0
            // TextKit sets a line's spacing below it at the top of the line after a divider, so a bar above one keeps its own.
            let beforeDivider = blocks.lines.indices.contains(index + 1) && blocks.lines[index + 1].paragraph?.block == .divider
            while quoteTops.count > nextLevels, let start = quoteTops.popLast() {
                let x = left + CGFloat(quoteTops.count) * typography.quoteStep
                let end = beforeDivider ? bottom : min(bottom, nextTop ?? bottom)
                marks.append(ComposerDrawnMark(kind: .quoteBar, rect: CGRect(x: x, y: start, width: typography.quoteBarWidth, height: max(0, end - start))))
            }
            switch line.paragraph?.block {
            case .bulletedItem, .numberedItem:
                if let list = line.list {
                    // The marker centres on its item's own line, also when an empty last line shares the item's fragment.
                    let rows = lineRows.first.map { (top: $0.minY, bottom: min($0.maxY, $0.minY + typography.lineHeight(of: line.paragraph?.block))) }
                        ?? (top: top, bottom: bottom)
                    let x = markerX(of: list, paragraph: line.paragraph, left: left, typography: typography)
                    marks.append(ComposerDrawnMark(kind: .marker(list.marker), rect: CGRect(x: x, y: rows.top, width: typography.markerBox, height: rows.bottom - rows.top)))
                }
            case .codeBlock:
                if line.startsBlock { openBox = top }
                if line.endsBlock, let start = openBox {
                    // The box ends below its last row's own line, not the paragraph spacing kept before the line after it.
                    let end = lineRows.last.map { $0.minY + typography.lineHeight(of: line.paragraph?.block) + typography.codeBoxBelow } ?? bottom
                    marks.append(ComposerDrawnMark(kind: .codeBox, rect: CGRect(x: left + inset, y: start, width: right - left - inset,
                                                                               height: max(0, min(end, bottom, nextTop ?? bottom) - start))))
                    openBox = nil
                }
            case .divider:
                // The message list's rule is one point thick, its margin kept above the next line.
                let margin = ((typography.lineHeight(of: .divider) - 1) / 2).rounded(.down)
                let y = nextTop.map { $0 - margin - 1 } ?? ((top + bottom - 1) / 2).rounded()
                marks.append(ComposerDrawnMark(kind: .rule, rect: CGRect(x: left, y: y, width: right - left, height: 1)))
            case .quote, .heading, .none:
                break
            }
        }
        return marks + inlineCode(of: view, blocks: blocks)
    }

    /// Where a list item's marker starts, set as Slack's box sets it: centred in the box before the item's text, except
    /// a roman number, which ends at the box's end. The space after a number ends the box's line, so it takes no room.
    private static func markerX(of list: ComposerListPlace, paragraph: ComposerParagraph?, left: CGFloat, typography: ComposerTypography) -> CGFloat {
        let end = left + typography.textIndent(of: paragraph) - typography.markerBoxEnd
        let width = NSAttributedString(string: list.marker, attributes: [.font: typography.font(for: .plain, in: nil)]).size().width
        let roman = paragraph?.block.isSameKind(as: .bulletedItem) == false && list.depth % 3 == 2
        return roman ? end - width : end - (typography.markerBox + width) / 2
    }

    /// The chips behind inline code: one per row a run of inline code covers, outside code blocks.
    private static func inlineCode(of view: ComposerTextView, blocks: ComposerBlockMarks) -> [ComposerDrawnMark] {
        guard let storage = view.storage, let layout = view.textLayoutManager, let content = view.textContentStorage else {
            return []
        }
        let origin = view.textContainerOrigin
        /// The text column's width: a chip's side at a line's edge (a wrap inside the code, or a chip that a wrap starts or
        /// ends a line with) is cut there, flush with the column, as Slack's message box cuts a wrapped code span.
        let column = layout.textContainer?.size.width ?? view.bounds.width
        var marks: [ComposerDrawnMark] = []
        for line in blocks.lines {
            for span in ComposerInlineCode.ranges(in: storage, paragraph: line.range) {
                guard let start = content.location(content.documentRange.location, offsetBy: span.location),
                    let end = content.location(start, offsetBy: span.length), let range = NSTextRange(location: start, end: end),
                    let font = storage.fontAttributes(in: NSRange(location: span.location, length: 1))[.font] as? NSFont
                else {
                    continue
                }
                layout.enumerateTextSegments(in: range, type: .standard, options: []) { segment, frame, baseline, _ in
                    guard let segment else { return true }
                    let first = content.offset(from: content.documentRange.location, to: segment.location)
                    let length = content.offset(from: segment.location, to: segment.endLocation)
                    guard length > 0 else { return true }
                    let advance = storage.attributedSubstring(from: NSRange(location: first, length: length)).size().width
                    // The segment's own edge lies half a kern before the code; the chip stands on the code's glyphs.
                    let start = ComposerInlineCode.glyphStart(at: first, layout: layout, content: content) ?? frame.minX
                    let inset = ComposerInlineCode.horizontalPadding + ComposerInlineCode.border
                    let top = font.ascender + ComposerInlineCode.topPadding + ComposerInlineCode.border
                    let bottom = -font.descender + ComposerInlineCode.bottomPadding + ComposerInlineCode.border
                    // TextKit independently rounds the line height and the baseline. Keep the full chip within
                    // the row when those round in opposite directions.
                    let y = max(frame.minY, min(frame.minY + baseline - top, frame.maxY - top - bottom))
                    let left = max(start - inset, 0)
                    let right = min(start + advance + inset, column)
                    let rect = CGRect(x: origin.x + left, y: origin.y + y, width: right - left, height: top + bottom)
                    // TextKit can return the final segment again at the document's end.
                    let mark = ComposerDrawnMark(kind: .inlineCode, rect: rect)
                    if marks.last != mark { marks.append(mark) }
                    return true
                }
            }
        }
        return marks
    }
}
