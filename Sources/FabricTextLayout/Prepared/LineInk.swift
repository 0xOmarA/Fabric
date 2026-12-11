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
        if let cachedInk { return cachedInk }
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

/// One drawn run of a line, for the in-app driver's inventory.
package struct LineDrawnRun {
    /// The words the run shows.
    package let text: String
    /// Where its glyphs start and end, from the line's origin.
    package let start: Double
    package let end: Double
    /// Its font's PostScript name and point size.
    package let fontName: String
    package let fontSize: Double
}

extension PreparedLine {
    /// The line's glyph runs with their words and font, left to right, split at tabs and inline objects, spacers left out.
    package func drawnRuns(in text: PreparedText) -> [LineDrawnRun] {
        let string = text.attributedString.string as NSString
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        var found: [LineDrawnRun] = []
        for run in runs {
            if offsets?.spacers[CTRunGetStringRange(run).location] != nil { continue }
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let font = attributes[kCTFontAttributeName].map { $0 as! CTFont }
            let name = font.map { CTFontCopyPostScriptName($0) as String } ?? ""
            let size = font.map { Double(CTFontGetSize($0)) } ?? 0
            var piece: [GlyphExtent] = []
            func close() {
                let indices = piece.map { sourceOffset(at: $0.stringIndex) }
                if let lower = indices.min(), let upper = indices.max(), upper < string.length,
                    let start = piece.map(\.x).min(), let end = piece.map({ $0.x + $0.advance }).max() {
                    // A glyph names only its cluster's first unit, so the text widens to whole characters.
                    let whole = string.rangeOfComposedCharacterSequences(for: NSRange(location: lower, length: upper - lower + 1))
                    found.append(LineDrawnRun(text: string.substring(with: whole),
                                              start: start, end: end, fontName: name, fontSize: size))
                }
                piece = []
            }
            for glyph in CoreTextBridge.glyphExtents(of: run).sorted(by: { $0.x < $1.x }) {
                let index = sourceOffset(at: glyph.stringIndex)
                let character = index < string.length ? string.character(at: index) : 0
                if character == 0x09 || character == 0xFFFC || character == 0x0A {
                    close()
                } else {
                    piece.append(glyph)
                }
            }
            close()
        }
        return found.sorted { $0.start < $1.start }
    }
}
