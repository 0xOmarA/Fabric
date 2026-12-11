internal import CoreGraphics
internal import CoreText
internal import Foundation

/// Breaks the attributed string into lines paragraph by paragraph and stacks them (ES 1.7.8: typesetting uses
/// `CTTypesetterSuggestLineBreak` and `CTTypesetterCreateLine`).
///
/// Each paragraph's lines start at its indents; right-to-left paragraphs are flush right with their indents on
/// the right, except a line wider than its column (one cluster wider than a very narrow column), which starts at
/// the left edge so its start stays visible. Every suggested break is moved forward to a grapheme boundary before the line is created, so no
/// line splits a cluster and every line holds at least one (C97).
enum Typesetter {
    /// The lines and paragraph frames of `attributed`, the string assembled from `content`, at `width`.
    static func typeset(
        _ attributed: NSAttributedString, content: BuiltContent, boundaries: GraphemeBoundaries, width: Double,
        metrics: StyleMetrics, alignmentDirection: TextDirection? = nil
    ) -> TypesetText {
        typeset(TypesettingSource(attributed, spans: content.spans, boundaries: boundaries), content: content,
                boundaries: boundaries, width: width, metrics: metrics, alignmentDirection: alignmentDirection)
    }

    static func typeset(
        _ source: TypesettingSource, content: BuiltContent, boundaries: GraphemeBoundaries, width: Double,
        metrics: StyleMetrics, alignmentDirection: TextDirection?, reflowLines: ReflowLines? = nil
    ) -> TypesetText {
        var stack = LineStack(emoji: (metrics.inlineEmojiSize, metrics.inlineEmojiAscent, metrics.inlineEmojiDescent))
        stack.reserve(content.leadingSpace)
        for paragraph in content.paragraphs {
            let direction = alignmentDirection ?? paragraph.direction
            stack.beginParagraph(spacing: paragraph.format.spacingBefore, direction: direction)
            switch paragraph.format.role {
            case .rule:
                stack.reserve(metrics.ruleHeight)
            case .text, .listItem, .tableRow:
                lines(of: paragraph, source: source, boundaries: boundaries, width: width, lineHeight: metrics.lineHeight,
                      reflowLines: reflowLines, into: &stack)
            case .emojiOnly:
                lines(of: paragraph, source: source, boundaries: boundaries, width: width, lineHeight: metrics.largeEmojiLineHeight,
                      reflowLines: reflowLines, into: &stack)
            case .code:
                // Slack's code box: the paragraph's indent holds the leading padding, the wrap width leaves the trailing
                // one with the copy button's room, and the paragraph's own height the top and bottom.
                stack.reserve(metrics.codePadding)
                lines(
                    of: paragraph, source: source, boundaries: boundaries, width: width, lineHeight: metrics.codeLineHeight,
                    trailingInset: metrics.codeTrailingInset, reflowLines: reflowLines, into: &stack)
                stack.reserve(metrics.codePadding)
            }
            stack.endParagraph(paragraph)
        }
        stack.reserve(content.trailingSpace)
        return stack.finish()
    }

    /// Typesets one paragraph's lines onto `stack`, each at least `lineHeight` tall, wrapping `trailingInset` before the
    /// column's trailing edge.
    private static func lines(
        of paragraph: ParagraphSpec, source: TypesettingSource, boundaries: GraphemeBoundaries, width: Double, lineHeight: Double,
        trailingInset: Double = 0, reflowLines: ReflowLines?, into stack: inout LineStack
    ) {
        let typesetter = source.typesetter
        let indents = paragraph.format.indents(within: width)
        let end = paragraph.range.upperBound
        var start = paragraph.range.lowerBound
        while start < end {
            let indent = start == paragraph.range.lowerBound ? indents.leading : indents.following
            let available = max(width - indent, 1)
            /// The source end chosen for this line.
            let lineEnd: Int
            /// The Core Text line and any offset map needed to read it.
            let shaped: (line: CTLine, offsets: LineTextOffsets?)
            let key: ReflowLines.Key?
            let cached: PreparedLine?
            if let code = source.code {
                /// The line after the padded text is fitted to the column.
                let fitted = code.shapeLine(start: start, limit: end, width: available - trailingInset, indent: indent, boundaries: boundaries)
                lineEnd = fitted.end
                shaped = (fitted.line, fitted.offsets)
                key = nil
                cached = nil
            } else {
                /// Core Text's suggested length before snapping to a grapheme boundary.
                let suggested = CTTypesetterSuggestLineBreakWithOffset(typesetter, start, max(available - trailingInset, 1), indent)
                let proposed = boundaries.lineEnd(start: start, suggestedCount: suggested, limit: end)
                lineEnd = SlashBreaks.end(proposed, start: start, limit: end, in: source.text, boundaries: boundaries) {
                    CTTypesetterSuggestClusterBreakWithOffset(typesetter, start, max(available - trailingInset, 1), indent)
                }
                let lookup = ReflowLines.Key(start: start, end: lineEnd, indent: indent)
                key = lookup
                cached = reflowLines?.lines[lookup]
                shaped = (cached?.line ?? CTTypesetterCreateLineWithOffset(typesetter, CFRange(start..<lineEnd), indent), nil)
            }
            let x: Double =
                switch stack.direction {
                case .leftToRight: indent
                case .rightToLeft: max(Double(CTLineGetPenOffsetForFlush(shaped.line, 1, available)), 0)
                }
            let exact = paragraph.format.role == .emojiOnly
            if let cached {
                stack.place(cached, x: x, lineHeight: lineHeight, exactHeight: exact)
            } else {
                stack.add(shaped.line, x: x, range: boundaries.snap(start..<lineEnd), lineHeight: lineHeight, exactHeight: exact, offsets: shaped.offsets)
                if let reflowLines, let key, reflowLines.lines.count < 256, let line = stack.lastLine {
                    reflowLines.lines[key] = PreparedLine(line: line.line, origin: line.origin, range: line.range,
                        metrics: line.metrics, padding: line.padding, offsets: nil, cachedInk: line.inkSegments)
                }
            }
            start = lineEnd
        }
    }
}

/// Line breaks still follow the new width. When the same source range fits again, its shaped glyphs and ink can be reused.
final class ReflowLines {
    struct Key: Hashable {
        let start: Int
        let end: Int
        let indent: Double
    }

    var lines: [Key: PreparedLine] = [:]
}

/// Immutable Core Text input shared across widths. Line breaks and geometry are still computed at each width.
struct TypesettingSource {
    let text: NSString
    let code: InlineCodeTypesetting?
    let typesetter: CTTypesetter

    init(_ attributed: NSAttributedString, spans: [Span], boundaries: GraphemeBoundaries) {
        text = attributed.string as NSString
        let code = InlineCodeTypesetting(attributed, spans: spans, boundaries: boundaries)
        self.code = code
        typesetter = code?.typesetter ?? CTTypesetterCreateWithAttributedString(attributed as CFAttributedString)
    }
}

/// The result of typesetting: lines, the paragraphs' vertical extents and the total height.
struct TypesetText {
    /// Lines top to bottom.
    let lines: [PreparedLine]
    /// Each paragraph's vertical extent, in paragraph order.
    let frames: [ParagraphFrame]
    /// Total height, rounded up to a whole point.
    let height: Double
}

/// Where a paragraph ended up vertically.
struct ParagraphFrame {
    /// The paragraph.
    let paragraph: ParagraphSpec
    /// The edge used by the paragraph and its decorations.
    let direction: TextDirection
    /// The top of its first line (or of its reserved space).
    let top: Double
    /// The bottom of its last line.
    let bottom: Double
}

/// The lines stacked so far and the current vertical position.
private struct LineStack {
    /// Lines so far.
    private var lines: [PreparedLine] = []
    var lastLine: PreparedLine? { lines.last }
    /// Paragraph frames so far.
    private var frames: [ParagraphFrame] = []
    /// The bottom of the content so far.
    private var y = 0.0
    /// The top of the open paragraph.
    private var paragraphTop = 0.0
    /// The edge the open paragraph aligns to.
    private(set) var direction: TextDirection = .leftToRight
    /// The ascent and descent an emoji among words counts with.
    let emoji: (size: Double, ascent: Double, descent: Double)

    /// An empty stack whose emoji among words count with `emoji`'s extent.
    init(emoji: (size: Double, ascent: Double, descent: Double)) {
        self.emoji = emoji
    }

    /// Starts a paragraph, after `spacing` unless it is the first.
    mutating func beginParagraph(spacing: Double, direction: TextDirection) {
        if !frames.isEmpty {
            y += spacing
        }
        paragraphTop = y
        self.direction = direction
    }

    /// Reserves `height` of empty space in the open paragraph.
    mutating func reserve(_ height: Double) {
        y += height
    }

    /// Uses the same glyphs at their new horizontal position and baseline.
    mutating func place(_ cached: PreparedLine, x: Double, lineHeight: Double, exactHeight: Bool) {
        let metrics = cached.metrics
        let baseline = exactHeight ? y + lineHeight - metrics.descent : y + cached.padding / 2 + metrics.ascent
        lines.append(PreparedLine(line: cached.line, origin: LayoutPoint(x: x, y: baseline), range: cached.range,
            metrics: metrics, padding: cached.padding, offsets: nil, cachedInk: cached.cachedInk))
        y += exactHeight ? lineHeight : metrics.height + cached.padding
    }

    /// Adds a line whose leading edge is at `x` below the content so far. A line shorter than `lineHeight` takes that
    /// height with the difference split evenly above and below its glyphs, as a CSS line height centres the text in
    /// its line box (Slack's 15 pt body on a 22.5 pt line).
    mutating func add(_ line: CTLine, x: Double, range: TextRange, lineHeight: Double, exactHeight: Bool, offsets: LineTextOffsets?) {
        if exactHeight {
            // An emoji-only line's box is exactly its height, the emoji's picture, which reaches below the baseline less
            // than its face's descent, inside it.
            let face = CoreTextBridge.metrics(of: line)
            let drop = face.descent * 0.4
            let box = LineMetrics(ascent: lineHeight - drop, descent: drop, leading: 0, width: face.width)
            lines.append(PreparedLine(
                line: line, origin: LayoutPoint(x: x, y: y + lineHeight - drop), range: range, metrics: box, padding: 0, offsets: offsets))
            y += lineHeight
            return
        }
        let metrics = CoreTextBridge.metrics(of: line, emoji: emoji)
        /// The extra room above and below the line's typographic bounds.
        let reserved = lineHeight - metrics.height
        /// The room each side needs for a chip around the line's code, which Slack's line holds without growing.
        let chip = (offsets?.hasSpacer(in: line) ?? false) ? CoreTextBridge.codeExtent(of: line).map {
            max($0.ascent + InlineCodeLayout.topPadding + InlineCodeLayout.border - metrics.ascent,
                $0.descent + InlineCodeLayout.bottomPadding + InlineCodeLayout.border - metrics.descent, 0)
        } ?? 0 : 0
        let extra = max(reserved, 2 * chip)
        let baseline = y + extra / 2 + metrics.ascent
        lines.append(PreparedLine(
            line: line, origin: LayoutPoint(x: x, y: baseline), range: range, metrics: metrics, padding: extra, offsets: offsets))
        y += metrics.height + extra
    }

    /// Closes the open paragraph.
    mutating func endParagraph(_ paragraph: ParagraphSpec) {
        frames.append(ParagraphFrame(paragraph: paragraph, direction: direction, top: paragraphTop, bottom: y))
    }

    /// The finished stack, its height reaching the last line's bottom as `PreparedLine` computes it (a padded line's
    /// bottom is summed in another order than `y`, so it can lie one rounding step below it), rounded up to the half
    /// point, a 2x display's pixel, so text on Slack's 22.5 pt lines keeps its height; a sum's rounding error of a few
    /// billionths of a point never adds a pixel.
    func finish() -> TypesetText {
        let bottom = max(y, lines.last?.bottom ?? 0)
        return TypesetText(lines: lines, frames: frames, height: max((bottom * 2 - 1e-6).rounded(.up) / 2, bottom))
    }
}

/// Slack's browser never wraps right after a slash inside a word, such as a URL path; a word wider than the line breaks at the edge.
enum SlashBreaks {
    /// `proposed`, or else the break after the line's last space, else the cluster break `edge` counts from `start`.
    static func end(_ proposed: Int, start: Int, limit: Int, in string: NSString, boundaries: GraphemeBoundaries, edge: () -> Int) -> Int {
        guard proposed < limit, proposed > start, string.character(at: proposed - 1) == 0x2F, !isSpace(string.character(at: proposed)) else {
            return proposed
        }
        var index = proposed - 1
        while index > start {
            if isSpace(string.character(at: index - 1)) { return index }
            index -= 1
        }
        return boundaries.lineEnd(start: start, suggestedCount: edge(), limit: limit)
    }

    /// Whether `unit` is a space or a line break, where a browser may wrap.
    private static func isSpace(_ unit: unichar) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x2028 || unit == 0x2029 || unit == 0x3000
    }
}
