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
        let inLine = index == kCFNotFound ? line.range.lowerBound.utf16Offset : index
        let clamped = min(max(inLine, line.range.lowerBound.utf16Offset), line.range.upperBound.utf16Offset)
        return boundaries.floor(clamped)
    }

    /// The interactive region under `point`, if any; the first in document order wins when regions nest (a link
    /// inside a spoiler reveals the spoiler first).
    package func region(at point: LayoutPoint) -> InteractiveRegion? {
        interactiveRegions.first { $0.contains(point) }
    }

    /// The highlight rectangles of a selection: one per line and visually contiguous piece.
    package func selectionRects(for range: TextRange) -> [LayoutRect] {
        glyphs.rects(covering: range)
    }

    /// The range between the boundaries nearest to two points, for a drag selection.
    package func range(from start: LayoutPoint, to end: LayoutPoint) -> TextRange {
        TextRange(characterIndex(at: start), characterIndex(at: end))
    }
}
