internal import Foundation

/// A prepared text cut after its first lines, for a surface that shows a message's opening only (the Pins tab's cards,
/// DESIGN.md 3.13.7: one to three lines of the body).
extension PreparedText {
    /// This text showing its first `count` lines only: the lines after them gone, its height ending at the last kept
    /// line's box, and every link, decoration and formula below that line dropped, a decoration that reaches past it
    /// (a code block's box) cut at it. The string, its grapheme boundaries and its glyph map stay whole, so what a
    /// kept line's ranges name is unchanged; nothing below the cut is drawn, hit or read from the lines. The text itself
    /// when it has `count` lines or fewer.
    package func limited(toLines count: Int) -> PreparedText {
        guard count > 0, lines.count > count else {
            return self
        }
        let kept = Array(lines.prefix(count))
        let bottom = kept[count - 1].bottom
        let regions = interactiveRegions.compactMap { region -> InteractiveRegion? in
            let rects = Self.cut(region.rects, at: bottom)
            return rects.isEmpty ? nil : InteractiveRegion(target: region.target, range: region.range, rects: rects)
        }
        let decorations = decorations.compactMap { decoration -> TextDecoration? in
            let rects = Self.cut(decoration.rects, at: bottom)
            return rects.isEmpty ? nil : TextDecoration(kind: decoration.kind, rects: rects)
        }
        let maths = maths.compactMap { region -> MathsRegion? in
            let rects = Self.cut(region.rects, at: bottom)
            return rects.isEmpty ? nil : MathsRegion(source: region.source, range: region.range, rects: rects, presentation: region.presentation)
        }
        let formulas = formulas.filter { $0.origin.y <= bottom }
        return PreparedText(
            lines: kept, size: LayoutSize(width: size.width, height: bottom), interactiveRegions: regions, decorations: decorations,
            attributedString: attributedString, boundaries: boundaries, glyphs: glyphs, objects: objects,
            maths: PlacedMaths(regions: maths, formulas: formulas))
    }

    /// This text showing only its lines `first` to `first + count - 1`, moved up so the first of them starts where the
    /// text did: what a search result shows when the words it matched lie below its opening lines (the owner's report
    /// 10 of 2026-11-22), drawn by the same row and in the same type as every other result. Every link, decoration and
    /// formula outside those lines is dropped and one that reaches past them is cut. The string, its grapheme boundaries
    /// and what each kept line's ranges name are unchanged. `limited(toLines:)` when `first` is 0 or out of range.
    package func window(fromLine first: Int, count: Int) -> PreparedText {
        guard first > 0, count > 0, first < lines.count else {
            return limited(toLines: count)
        }
        let top = lines[first].top
        let kept = Array(lines[first..<min(first + count, lines.count)])
        let bottom = kept[kept.count - 1].bottom
        let moved = kept.map { line in
            PreparedLine(
                line: line.line, origin: LayoutPoint(x: line.origin.x, y: line.origin.y - top), range: line.range, metrics: line.metrics,
                padding: line.padding, offsets: line.offsets)
        }
        let regions = interactiveRegions.compactMap { region -> InteractiveRegion? in
            let rects = Self.moved(region.rects, from: top, to: bottom)
            return rects.isEmpty ? nil : InteractiveRegion(target: region.target, range: region.range, rects: rects)
        }
        let decorations = decorations.compactMap { decoration -> TextDecoration? in
            let rects = Self.moved(decoration.rects, from: top, to: bottom)
            return rects.isEmpty ? nil : TextDecoration(kind: decoration.kind, rects: rects)
        }
        let maths = maths.compactMap { region -> MathsRegion? in
            let rects = Self.moved(region.rects, from: top, to: bottom)
            return rects.isEmpty ? nil : MathsRegion(source: region.source, range: region.range, rects: rects, presentation: region.presentation)
        }
        let formulas = formulas.filter { $0.origin.y > top && $0.origin.y <= bottom }.map { $0.moved(up: top) }
        return PreparedText(
            lines: moved, size: LayoutSize(width: size.width, height: bottom - top), interactiveRegions: regions, decorations: decorations,
            attributedString: attributedString, boundaries: boundaries, glyphs: GlyphMap(moved), objects: objects,
            maths: PlacedMaths(regions: maths, formulas: formulas))
    }

    /// The parts of `rects` between `top` and `bottom`, moved up by `top`: those wholly outside dropped, those reaching
    /// past either edge cut at it.
    private static func moved(_ rects: [LayoutRect], from top: Double, to bottom: Double) -> [LayoutRect] {
        rects.compactMap { rect in
            let start = max(rect.y, top)
            let end = min(rect.y + rect.height, bottom)
            guard end > start else {
                return nil
            }
            return LayoutRect(x: rect.x, y: start - top, width: rect.width, height: end - start)
        }
    }

    /// The parts of `rects` above `bottom`: those wholly below it dropped, those reaching past it cut at it.
    private static func cut(_ rects: [LayoutRect], at bottom: Double) -> [LayoutRect] {
        rects.compactMap { rect in
            guard rect.y < bottom else {
                return nil
            }
            return LayoutRect(x: rect.x, y: rect.y, width: rect.width, height: min(rect.height, bottom - rect.y))
        }
    }
}
