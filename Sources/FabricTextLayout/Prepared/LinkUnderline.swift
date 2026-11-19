internal import CoreText
internal import Foundation

extension PreparedText {
    /// Where an underline of `region` is drawn, one rectangle per rectangle of the region, in the text's flipped space:
    /// at the underline position and thickness of the font the region's first character is set in, measured from the
    /// baseline of the line the rectangle lies on, as Core Text places an underline (the hovered link, DESIGN C41). Read
    /// from the lines already typeset: nothing is laid out again.
    package func underline(of region: InteractiveRegion) -> [LayoutRect] {
        let start = region.range.lowerBound.utf16Offset
        let font = lines.lazy.compactMap { line in Self.font(at: start, in: line) }.first
        let position = font.map { Double(CTFontGetUnderlinePosition($0)) } ?? -1.5
        let thickness = max(font.map { Double(CTFontGetUnderlineThickness($0)) } ?? 1, 1)
        return region.rects.compactMap { rect in
            let middle = rect.y + rect.height / 2
            guard let line = lines.first(where: { $0.top <= middle && middle <= $0.bottom }) else {
                return nil
            }
            // The space is flipped: below the baseline is a larger y, and Core Text's position is negative below it.
            return LayoutRect(x: rect.x, y: line.origin.y - position - thickness / 2, width: rect.width, height: thickness)
        }
    }

    /// The font of the run of `line` holding the UTF-16 offset `offset`, nil when the line holds none.
    private static func font(at offset: Int, in line: PreparedLine) -> CTFont? {
        let runs = CTLineGetGlyphRuns(line.line) as? [CTRun] ?? []
        let run = runs.first { run in
            let range = CTRunGetStringRange(run)
            return line.sourceOffset(at: range.location) <= offset && offset < line.sourceOffset(at: range.location + range.length)
        }
        return run.flatMap(CoreTextBridge.font(of:))
    }
}
