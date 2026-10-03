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

    /// The map of `lines`.
    init(_ lines: [PreparedLine]) {
        self.lines = lines.map { line in
            let runs = CTLineGetGlyphRuns(line.line) as? [CTRun] ?? []
            return LineGlyphs(line: line, extents: runs.flatMap(CoreTextBridge.glyphExtents(of:)))
        }
    }

    /// The line-box rectangles that `range` covers, top to bottom and left to right within a line.
    func rects(covering range: TextRange) -> [LayoutRect] {
        pieces(covering: range).map { piece in
            LayoutRect(x: piece.x, y: piece.line.top, width: piece.width, height: piece.line.metrics.height)
        }
    }

    /// The horizontal pieces of `range` on each line it touches, with the line they lie on.
    func pieces(covering range: TextRange) -> [LinePiece] {
        guard !range.isEmpty else {
            return []
        }
        let wanted = range.utf16Range
        return lines.filter { $0.line.range.overlaps(wanted) }.flatMap { glyphs in
            let intervals = glyphs.extents.filter { wanted.contains($0.stringIndex) }
                .map { HorizontalInterval(start: $0.x, end: $0.x + $0.advance) }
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
