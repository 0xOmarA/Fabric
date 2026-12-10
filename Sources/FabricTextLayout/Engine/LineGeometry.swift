internal import CoreText

/// Where every glyph of a text's lines sits, for locating text ranges: interactive regions, inline decorations and
/// selection highlights are drawn from it.
///
/// A range is located glyph by glyph (`CoreTextBridge.glyphExtents`), so a range inside a right-to-left run, or
/// one that crosses a direction change, gets one rectangle per visually contiguous piece instead of a box that
/// covers glyphs outside it. The glyphs of each line are read from Core Text once, however many ranges are located
/// on it.
struct GlyphMap {
    /// Each line with its glyphs.
    private let lines: [LineGlyphs]
    /// Each line's UTF-16 range, in line order, for finding the lines a range touches without visiting the others.
    private let ranges: [Range<Int>]

    /// The map of `lines`.
    init(_ lines: [PreparedLine]) {
        self.lines = lines.map { line in
            let runs = CTLineGetGlyphRuns(line.line) as? [CTRun] ?? []
            /// The glyph positions in Core Text's coordinates.
            let extents = runs.flatMap(CoreTextBridge.glyphExtents(of:))
            guard let offsets = line.offsets else {
                return LineGlyphs(line: line, extents: extents, padding: [])
            }
            /// The glyphs and spacers indexed by the source characters they belong to.
            var mapped: [GlyphExtent] = []
            /// The geometry reserved for chip padding, kept separate from the selectable text.
            var padding: [GlyphExtent] = []
            for glyph in extents {
                if let owner = offsets.spacers[glyph.stringIndex] {
                    padding.append(GlyphExtent(stringIndex: owner, x: glyph.x, advance: glyph.advance))
                } else {
                    mapped.append(GlyphExtent(stringIndex: line.sourceOffset(at: glyph.stringIndex), x: glyph.x, advance: glyph.advance))
                }
            }
            return LineGlyphs(line: line, extents: mapped, padding: padding)
        }
        ranges = lines.map(\.range.utf16Range)
    }

    /// The source offset of the glyph under the point, if it falls on selectable text.
    func sourceOffset(at point: LayoutPoint) -> Int? {
        guard let glyphs = lines.first(where: { point.y >= $0.line.top && point.y < $0.line.bottom }) else {
            return nil
        }
        let x = point.x - glyphs.line.origin.x
        return glyphs.extents.first { glyph in
            let end = glyph.x + glyph.advance
            return x >= min(glyph.x, end) && x < max(glyph.x, end)
        }?.stringIndex
    }

    /// The positions in `ranges` of the ranges that share a UTF-16 unit with `wanted`, found by binary search.
    ///
    /// The typesetter hands out lines in text order, each starting where the one before ended, so the ranges are
    /// ascending and disjoint and the ones `wanted` touches are one run of positions. A text's every span is located
    /// this way, so a search that visited every line would make a long body's layout grow with its spans times its
    /// lines (a 64 KiB body holds about a thousand of each).
    static func lineIndices(overlapping wanted: Range<Int>, in ranges: [Range<Int>]) -> Range<Int> {
        guard !wanted.isEmpty else {
            return 0..<0
        }
        let first = partition(ranges) { $0.upperBound > wanted.lowerBound }
        let end = partition(ranges) { $0.lowerBound >= wanted.upperBound }
        return first..<max(first, end)
    }

    /// The first position in `ranges` whose range satisfies `isAfter`, which is false up to some position and true
    /// from there on; `ranges.count` when none does.
    private static func partition(_ ranges: [Range<Int>], where isAfter: (Range<Int>) -> Bool) -> Int {
        var low = 0
        var high = ranges.count
        while low < high {
            let middle = low + (high - low) / 2
            if isAfter(ranges[middle]) {
                high = middle
            } else {
                low = middle + 1
            }
        }
        return low
    }

    /// The rectangles of the glyphs' line box (ascent to descent, without the line's padding) that `range` covers, top
    /// to bottom and left to right within a line, so pills, spoilers and code backgrounds hug the text.
    func rects(covering range: TextRange, includingPadding: Bool = false) -> [LayoutRect] {
        pieces(covering: range, includingPadding: includingPadding).map { piece in
            if piece.includesPadding {
                return piece.inlineCodeRect
            }
            return LayoutRect(x: piece.x, y: piece.line.glyphTop, width: piece.width, height: piece.line.metrics.height)
        }
    }

    /// The horizontal pieces of `range` on each line it touches, with the line they lie on.
    func pieces(covering range: TextRange, includingPadding: Bool = false) -> [LinePiece] {
        guard !range.isEmpty else {
            return []
        }
        let wanted = range.utf16Range
        return lines[Self.lineIndices(overlapping: wanted, in: ranges)].flatMap { glyphs in
            // A glyph Lato's kerning gives a negative advance (a mark or a zero-width character before a kerned pair)
            // spans from its pen position back by the advance, never a negative width.
            /// The positions of the source glyphs covered by the range.
            var intervals = glyphs.extents.filter { wanted.contains($0.stringIndex) }.map { HorizontalInterval($0, isPadding: false) }
            if includingPadding {
                intervals += glyphs.padding.filter { wanted.contains($0.stringIndex) }.map { HorizontalInterval($0, isPadding: true) }
            }
            return HorizontalInterval.merged(intervals).map { interval in
                LinePiece(line: glyphs.line, x: glyphs.line.origin.x + interval.start, width: interval.end - interval.start, includesPadding: interval.includesPadding)
            }
        }
    }
}

/// One line and its glyphs.
private struct LineGlyphs {
    /// The line.
    let line: PreparedLine
    /// Its glyphs in run order.
    let extents: [GlyphExtent]
    /// The blank advances at the ends of code fragments.
    let padding: [GlyphExtent]
}

/// A horizontal piece of a range on one line.
struct LinePiece {
    /// The line.
    let line: PreparedLine
    /// The piece's left edge in the text's coordinate space.
    let x: Double
    /// The piece's width.
    let width: Double
    /// Whether this piece contains a reserved edge of a chip.
    let includesPadding: Bool

    /// The piece's rectangle including the chip's vertical padding and border.
    var inlineCodeRect: LayoutRect {
        /// The code's own extent, which the chip pads as Slack's inline code box does.
        let code = CoreTextBridge.codeExtent(of: line.line) ?? (line.metrics.ascent, line.metrics.descent)
        /// The distance from the baseline to the top of the chip.
        let above = code.ascent + InlineCodeLayout.topPadding + InlineCodeLayout.border
        /// The distance from the baseline to the bottom of the chip.
        let below = code.descent + InlineCodeLayout.bottomPadding + InlineCodeLayout.border
        return LayoutRect(x: x, y: line.origin.y - above, width: width, height: above + below)
    }
}

/// A horizontal extent relative to a line origin.
private struct HorizontalInterval {
    /// The left edge.
    let start: Double
    /// The right edge.
    let end: Double
    /// Whether this interval includes a reserved edge of a chip.
    let includesPadding: Bool

    /// The interval occupied by a glyph or a padding spacer.
    init(_ extent: GlyphExtent, isPadding: Bool) {
        self.init(start: min(extent.x, extent.x + extent.advance), end: max(extent.x, extent.x + extent.advance), includesPadding: isPadding)
    }

    /// A merged interval, with its chip padding if any.
    private init(start: Double, end: Double, includesPadding: Bool) {
        self.start = start
        self.end = end
        self.includesPadding = includesPadding
    }

    /// The intervals sorted and merged where they touch or overlap: one per visually contiguous piece.
    static func merged(_ intervals: [HorizontalInterval]) -> [HorizontalInterval] {
        intervals.sorted { $0.start < $1.start }.reduce(into: [HorizontalInterval]()) { merged, next in
            guard let last = merged.last, next.start <= last.end + touchTolerance else {
                merged.append(next)
                return
            }
            _ = merged.popLast()
            merged.append(HorizontalInterval(start: last.start, end: max(last.end, next.end), includesPadding: last.includesPadding || next.includesPadding))
        }
    }

    /// How far apart two glyph extents may be and still count as touching (rounding in Core Text's positions).
    private static let touchTolerance = 0.5
}
