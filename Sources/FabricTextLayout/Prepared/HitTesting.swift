internal import CoreGraphics
internal import CoreText

/// Hit-testing and selection geometry: what `MessageTextView` asks when the user clicks, drags, hovers or moves
/// the accessibility cursor.
extension PreparedText {
    /// The grapheme boundary closest to `point`, for placing a caret or starting a selection.
    ///
    /// A point above the first line maps into the first line, one below the last line into the last; within a
    /// line Core Text picks the caret position, which is then snapped down to a boundary.
    package func characterIndex(at point: LayoutPoint) -> TextIndex {
        guard let line = lines.first(where: { point.y < $0.bottom }) ?? lines.last else {
            return boundaries.floor(0)
        }
        let index = CTLineGetStringIndexForPosition(line.line, CGPoint(x: point.x - line.origin.x, y: 0))
        let inLine = index == kCFNotFound ? line.range.lowerBound.utf16Offset : line.sourceOffset(at: index)
        let clamped = min(max(inLine, line.range.lowerBound.utf16Offset), line.range.upperBound.utf16Offset)
        return boundaries.floor(clamped)
    }

    /// The start of the grapheme under the point, using the glyph itself rather than the nearest caret position.
    package func glyphIndex(at point: LayoutPoint) -> TextIndex? {
        glyphs.sourceOffset(at: point).map(boundaries.floor)
    }

    /// The interactive region under `point` while every spoiler is covered: a covered spoiler wins over the link or pill
    /// inside it, so the first press reveals it (`region(at:revealed:)`).
    package func region(at point: LayoutPoint) -> InteractiveRegion? {
        region(at: point, revealed: [])
    }

    /// The interactive region a press at `point` reaches while the spoilers of `revealed` are shown, if any: a covered
    /// spoiler wins over anything inside it, the outermost when covered spoilers nest, so a press on a link under a
    /// covered spoiler reveals the spoiler and opens nothing, and only a press on the revealed link opens it; a revealed
    /// spoiler is no region (a press on its text selects); of other nested regions the innermost wins.
    ///
    /// A span is recorded after the spans inside it (`InlineWriter` writes the children first), so an outer region
    /// comes later in `interactiveRegions` than the regions inside it.
    package func region(at point: LayoutPoint, revealed: Set<SpoilerID>) -> InteractiveRegion? {
        regionIndex(at: point, revealed: revealed).map { interactiveRegions[$0] }
    }

    /// The position in `interactiveRegions` of the region `region(at:revealed:)` finds.
    package func regionIndex(at point: LayoutPoint, revealed: Set<SpoilerID>) -> Int? {
        let hits = interactiveRegions.indices.filter { interactiveRegions[$0].contains(point) }
        let covered = hits.last { index in
            guard case .spoiler(let spoiler) = interactiveRegions[index].target else {
                return false
            }
            return !revealed.contains(spoiler)
        }
        if let covered {
            return covered
        }
        return hits.first { index in
            if case .spoiler = interactiveRegions[index].target {
                return false
            }
            return true
        }
    }

    /// The highlight rectangles of a selection: one per line and visually contiguous piece.
    package func selectionRects(for range: TextRange) -> [LayoutRect] {
        glyphs.rects(covering: range)
    }

    /// The range between the boundaries nearest to two points, for a drag selection.
    package func range(from start: LayoutPoint, to end: LayoutPoint) -> TextRange {
        TextRange(characterIndex(at: start), characterIndex(at: end))
    }

    /// The range from the boundary nearest `start` to the text's end (`towardEnd`) or to its start: a drag selection
    /// that left the text, down or up, through the next messages (B-130).
    package func range(from start: LayoutPoint, towardEnd: Bool) -> TextRange {
        TextRange(characterIndex(at: start), towardEnd ? fullRange.upperBound : fullRange.lowerBound)
    }
}
