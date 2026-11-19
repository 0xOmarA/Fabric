package import AppKit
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
        for line in lines {
            guard let paragraph = line.paragraph, paragraph.block.isListItem else {
                levels.removeAll()
                previousDepth = -1
                counted.append(nil)
                continue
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
                case .numberedItem(let start): "\(start.number(at: level.count - 1))."
                case .bulletedItem, .quote, .codeBlock, .heading: Self.bullet(depth: depth)
                }
            counted.append((depth, level.count, level.group, marker))
        }
        self.lines = lines.enumerated().map { index, line in
            let kind = line.paragraph?.block
            let sameAsBefore = index > 0 && Self.sameBlock(lines[index - 1].paragraph?.block, kind)
            let sameAsAfter = index + 1 < lines.count && Self.sameBlock(lines[index + 1].paragraph?.block, kind)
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

    /// A list item's bullet at `depth` (0 for a top-level list), the message list's: a disc, a circle, a square.
    static func bullet(depth: Int) -> String {
        switch depth {
        case ...0: "\u{2022}"
        case 1: "\u{25E6}"
        default: "\u{25AA}"
        }
    }

    /// Whether two lines' blocks draw as one block: quotes with quotes, code with code, list items with list items.
    private static func sameBlock(_ lhs: ComposerBlock?, _ rhs: ComposerBlock?) -> Bool {
        guard let lhs, let rhs else {
            return false
        }
        if lhs.isListItem, rhs.isListItem {
            return true
        }
        return lhs.isSameKind(as: rhs)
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

/// One mark as drawn: what it is and where, in the text view's coordinates.
nonisolated package struct ComposerDrawnMark: Equatable {
    /// What is drawn.
    package let kind: ComposerMarkKind
    /// Where.
    package let rect: CGRect
}

/// The kinds of mark.
nonisolated package enum ComposerMarkKind: Equatable {
    /// A list item's bullet or number, drawn in the text's colour.
    case marker(String)
    /// A quote's bar, the message list's `quoteBar`.
    case quoteBar
    /// A code block's box behind its lines, the message list's `codeBlockFill` with its `codeBlockEdge`.
    case codeBox
    /// Inline code's chip behind its run, the message list's `inlineCodeFill` with its `inlineCodeEdge`.
    case inlineCode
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
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout, .ensuresExtraLineFragment]) { fragment in
            let start = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            let frame = fragment.layoutFragmentFrame
            let lines = fragment.textLineFragments
            // Each row reaches down to the next row of its fragment, the last to the fragment's foot: a line's own
            // typographic bounds leave out the room its paragraph's fixed line height adds.
            for (index, line) in lines.enumerated() {
                let top = frame.minY + line.typographicBounds.minY
                let bottom = index + 1 < lines.count ? frame.minY + lines[index + 1].typographicBounds.minY : frame.maxY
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
        var openBox: (kind: ComposerMarkKind, top: CGFloat)?
        for (index, line) in blocks.lines.enumerated() {
            let lineRows = rowsOfLine[index]
            let top = lineRows.map(\.minY).min() ?? (rows.last?.maxY ?? origin.y)
            let bottom = lineRows.map(\.maxY).max() ?? (top + typography.lineHeight(of: line.paragraph?.block))
            switch line.paragraph?.block {
            case .bulletedItem, .numberedItem:
                if let list = line.list, let first = lineRows.first {
                    let x = left + typography.listStep * Double(list.depth)
                    marks.append(ComposerDrawnMark(kind: .marker(list.marker), rect: CGRect(x: x, y: first.minY, width: typography.listStep, height: first.maxY - first.minY)))
                } else if let list = line.list {
                    let x = left + typography.listStep * Double(list.depth)
                    marks.append(ComposerDrawnMark(kind: .marker(list.marker), rect: CGRect(x: x, y: top, width: typography.listStep, height: bottom - top)))
                }
            case .quote, .codeBlock:
                let kind: ComposerMarkKind = line.paragraph?.block.isSameKind(as: .quote) == true ? .quoteBar : .codeBox
                if line.startsBlock {
                    openBox = (kind, top)
                }
                if line.endsBlock, let box = openBox {
                    let rect: CGRect =
                        switch kind {
                        case .quoteBar: CGRect(x: left, y: box.top, width: typography.quoteBarWidth, height: bottom - box.top)
                        case .codeBox, .marker, .inlineCode: CGRect(x: left, y: box.top, width: right - left, height: bottom - box.top)
                        }
                    marks.append(ComposerDrawnMark(kind: kind, rect: rect))
                    openBox = nil
                }
            case .heading, .none:
                break
            }
        }
        return marks + inlineCode(of: view, blocks: blocks)
    }

    /// The chips behind inline code: one per row a run of inline code covers, outside code blocks.
    private static func inlineCode(of view: ComposerTextView, blocks: ComposerBlockMarks) -> [ComposerDrawnMark] {
        guard let storage = view.storage, let layout = view.textLayoutManager, let content = view.textContentStorage else {
            return []
        }
        let origin = view.textContainerOrigin
        var marks: [ComposerDrawnMark] = []
        for line in blocks.lines {
            for span in ComposerInlineCode.ranges(in: storage, paragraph: line.range) {
                guard let start = content.location(content.documentRange.location, offsetBy: span.location),
                    let end = content.location(start, offsetBy: span.length), let range = NSTextRange(location: start, end: end),
                    let font = storage.fontAttributes(in: NSRange(location: span.location, length: 1))[.font] as? NSFont
                else {
                    continue
                }
                let lineHeight = view.typography.lineHeight(of: line.paragraph?.block) + ComposerInlineCode.lineAdvance
                let lift = ComposerTypography.centring(font, inLine: lineHeight)
                layout.enumerateTextSegments(in: range, type: .standard, options: []) { segment, frame, baseline, _ in
                    guard let segment else { return true }
                    let first = content.offset(from: content.documentRange.location, to: segment.location)
                    let length = content.offset(from: segment.location, to: segment.endLocation)
                    guard length > 0 else { return true }
                    let advance = storage.attributedSubstring(from: NSRange(location: first, length: length)).size().width
                    let inset = ComposerInlineCode.horizontalPadding + ComposerInlineCode.border
                    let top = font.ascender + ComposerInlineCode.topPadding + ComposerInlineCode.border
                    let bottom = -font.descender + ComposerInlineCode.bottomPadding + ComposerInlineCode.border
                    // TextKit independently rounds the line height and the baseline. Keep the full chip within
                    // the row when those round in opposite directions.
                    let y = max(frame.minY, min(frame.minY + baseline - lift - top, frame.maxY - top - bottom))
                    let rect = CGRect(x: origin.x + frame.minX - inset, y: origin.y + y, width: advance + 2 * inset, height: top + bottom)
                    // TextKit can return the final segment again at the document's end.
                    let mark = ComposerDrawnMark(kind: .inlineCode, rect: rect)
                    if marks.last != mark { marks.append(mark) }
                    return true
                }
            }
        }
        return marks
    }

    /// Draws `marks`: boxes, bars and chips behind the text, markers in the text's colour in the indent.
    static func draw(_ marks: [ComposerDrawnMark], typography: ComposerTypography) {
        for mark in marks {
            switch mark.kind {
            case .codeBox:
                let box = NSBezierPath(roundedRect: mark.rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
                FabricColor.color(.codeBlockFill).setFill()
                box.fill()
                FabricColor.color(.codeBlockEdge).setStroke()
                box.lineWidth = 1
                box.stroke()
            case .inlineCode:
                let border = ComposerInlineCode.border
                let radius = ComposerInlineCode.radius
                let chip = NSBezierPath(roundedRect: mark.rect.insetBy(dx: border / 2, dy: border / 2), xRadius: radius, yRadius: radius)
                FabricColor.color(.inlineCodeFill).setFill()
                chip.fill()
                FabricColor.color(.inlineCodeEdge).setStroke()
                chip.lineWidth = border
                chip.stroke()
            case .quoteBar:
                FabricColor.color(.quoteBar).setFill()
                NSBezierPath(roundedRect: mark.rect, xRadius: mark.rect.width / 2, yRadius: mark.rect.width / 2).fill()
            case .marker(let marker):
                let font = typography.font(for: .plain, in: nil)
                let text = NSAttributedString(string: marker, attributes: [.font: font, .foregroundColor: FabricColor.color(.composerText)])
                let size = text.size()
                let point = CGPoint(x: mark.rect.minX, y: mark.rect.midY - size.height / 2)
                text.draw(at: point)
            }
        }
    }
}
