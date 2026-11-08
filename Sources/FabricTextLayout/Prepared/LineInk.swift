package import CoreGraphics
internal import CoreText
internal import Foundation

/// A stretch of a line whose runs share one ink, left to right.
package struct LineInkSegment {
    /// Where the stretch starts, from the line's origin.
    package let start: Double
    /// Where it ends, from the line's origin.
    package let end: Double
    /// The colour its runs name (a link, a mention, a sender's colour); nil for runs in the context's fill.
    package let colour: CGColor?
}

extension PreparedLine {
    /// The line's stretches of one ink, left to right, so a drawer can set the context's fill to each one's colour
    /// before drawing the line clipped to it (every run draws in the context's fill, `LayoutResources`). A line in one
    /// ink is one stretch; a line with no glyphs has none.
    package var inkSegments: [LineInkSegment] {
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        let pieces = runs.compactMap { run -> LineInkSegment? in
            let glyphs = CoreTextBridge.glyphExtents(of: run)
            guard let start = glyphs.map(\.x).min(), let end = glyphs.map({ $0.x + $0.advance }).max() else {
                return nil
            }
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let colour = attributes[kCTForegroundColorAttributeName].flatMap { value -> CGColor? in
                CFGetTypeID(value as CFTypeRef) == CGColor.typeID ? (value as! CGColor) : nil
            }
            return LineInkSegment(start: start, end: end, colour: colour)
        }
        return pieces.sorted { $0.start < $1.start }.reduce(into: []) { merged, piece in
            guard let last = merged.last, Self.sameInk(last.colour, piece.colour) else {
                merged.append(piece)
                return
            }
            merged[merged.count - 1] = LineInkSegment(start: last.start, end: max(last.end, piece.end), colour: last.colour)
        }
    }

    /// Whether two inks are the same: both the context's, or equal colours.
    private static func sameInk(_ first: CGColor?, _ second: CGColor?) -> Bool {
        switch (first, second) {
        case (.none, .none): true
        case (.some(let first), .some(let second)): first == second
        default: false
        }
    }
}
