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
    /// A role the message view resolves in its current appearance.
    package let role: LineInkRole?
}

/// Built-in run inks that a message view resolves at draw time.
package enum LineInkRole: String, Sendable {
    /// Hyperlink text.
    case link
    /// A mention pill's text.
    case mention
    /// The `@room` pill's bold text.
    case roomMention
    /// Inline code text.
    case inlineCode
    /// A code block's text.
    case codeBlock
    /// A word the search result matched.
    case searchMatch
    /// A quiet mark after the last word, such as "(edited)".
    case meta
}

extension PreparedLine {
    /// The line's stretches of one ink, left to right, so a drawer can set the context's fill to each one's colour
    /// before drawing the line clipped to it (every run draws in the context's fill, `LayoutResources`). A line in one
    /// ink is one stretch; a line with no glyphs has none.
    package var inkSegments: [LineInkSegment] {
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        let pieces = runs.compactMap { run -> LineInkSegment? in
            // Spacers carry no ink and do not need a clip of their own.
            if offsets?.spacers[CTRunGetStringRange(run).location] != nil { return nil }
            let glyphs = CoreTextBridge.glyphExtents(of: run)
            guard let start = glyphs.map(\.x).min(), let end = glyphs.map({ $0.x + $0.advance }).max() else {
                return nil
            }
            /// The ink role, if the run has one.
            let role = ((CTRunGetAttributes(run) as NSDictionary)[LayoutResources.inkRoleAttribute] as? String).flatMap(LineInkRole.init(rawValue:))
            return LineInkSegment(start: start, end: end, colour: CoreTextBridge.namedColor(of: run), role: role)
        }
        return pieces.sorted { $0.start < $1.start }.reduce(into: []) { merged, piece in
            guard let last = merged.last, last.role == piece.role, Self.sameInk(last.colour, piece.colour) else {
                merged.append(piece)
                return
            }
            merged[merged.count - 1] = LineInkSegment(
                start: last.start, end: max(last.end, piece.end), colour: last.colour, role: last.role)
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
