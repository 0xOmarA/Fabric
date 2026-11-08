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
            return LineGlyphs(line: line, extents: runs.flatMap(CoreTextBridge.glyphExtents(of:)))
        }
        ranges = lines.map(\.range.utf16Range)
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
    func rects(covering range: TextRange) -> [LayoutRect] {
        pieces(covering: range).map { piece in
            LayoutRect(x: piece.x, y: piece.line.glyphTop, width: piece.width, height: piece.line.metrics.height)
        }
    }

    /// The horizontal pieces of `range` on each line it touches, with the line they lie on.
    func pieces(covering range: TextRange) -> [LinePiece] {
        guard !range.isEmpty else {
            return []
        }
        let wanted = range.utf16Range
        return lines[Self.lineIndices(overlapping: wanted, in: ranges)].flatMap { glyphs in
            // A glyph Lato's kerning gives a negative advance (a mark or a zero-width character before a kerned pair)
            // spans from its pen position back by the advance, never a negative width.
            let intervals = glyphs.extents.filter { wanted.contains($0.stringIndex) }
                .map { HorizontalInterval(start: min($0.x, $0.x + $0.advance), end: max($0.x, $0.x + $0.advance)) }
            return HorizontalInterval.merged(intervals).map { interval in
                LinePiece(line: glyphs.line, x: glyphs.line.origin.x + interval.start, width: interval.end - interval.start)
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
}

/// A horizontal piece of a range on one line.
struct LinePiece {
    /// The line.
    let line: PreparedLine
    /// The piece's left edge in the text's coordinate space.
    let x: Double
    /// The piece's width.
    let width: Double
}

/// A horizontal extent relative to a line origin.
private struct HorizontalInterval {
    /// The left edge.
    let start: Double
    /// The right edge.
    let end: Double

    /// The intervals sorted and merged where they touch or overlap: one per visually contiguous piece.
    static func merged(_ intervals: [HorizontalInterval]) -> [HorizontalInterval] {
        intervals.sorted { $0.start < $1.start }.reduce(into: [HorizontalInterval]()) { merged, next in
            guard let last = merged.last, next.start <= last.end + touchTolerance else {
                merged.append(next)
                return
            }
            _ = merged.popLast()
            merged.append(HorizontalInterval(start: last.start, end: max(last.end, next.end)))
        }
    }

    /// How far apart two glyph extents may be and still count as touching (rounding in Core Text's positions).
    private static let touchTolerance = 0.5
}
