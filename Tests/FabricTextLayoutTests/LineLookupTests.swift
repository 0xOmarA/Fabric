import Testing

@testable import FabricTextLayout

/// The glyph map finds the lines a range touches by binary search over the lines' ranges, which the typesetter
/// hands out ascending and disjoint; the search must find exactly the lines a scan of every line finds, so regions,
/// decorations and selection rectangles stay what they were.
struct LineLookupTests {
    /// Line ranges as the typesetter hands them out: ascending, disjoint and non-empty, with gaps where a rule's
    /// separator lies outside every line, and one-unit lines beside longer ones.
    static let lines: [Range<Int>] = [0..<5, 5..<9, 10..<14, 14..<20, 22..<23, 23..<30, 30..<31]

    /// Every range from before the first line to past the last one, empty ones included, finds exactly the lines
    /// that share a UTF-16 unit with it, the ones a scan of every line finds; with no lines it finds none.
    @Test func everyRangeFindsExactlyTheLinesAScanOfEveryLineFinds() {
        // Arrange
        let wanted = (0...33).flatMap { lower in (lower...33).map { lower..<$0 } }
        let scanned = wanted.map { range in Self.lines.indices.filter { Self.lines[$0].overlaps(range) } }

        // Act
        let found = wanted.map { Array(GlyphMap.lineIndices(overlapping: $0, in: Self.lines)) }
        let foundWithoutLines = wanted.map { GlyphMap.lineIndices(overlapping: $0, in: []) }
        let mostLinesFound = found.map(\.count).max()

        // Assert
        #expect(found == scanned)
        #expect(foundWithoutLines == Array(repeating: 0..<0, count: wanted.count))
        #expect(mostLinesFound == Self.lines.count)
    }
}
