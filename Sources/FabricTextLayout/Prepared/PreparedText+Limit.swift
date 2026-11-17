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
