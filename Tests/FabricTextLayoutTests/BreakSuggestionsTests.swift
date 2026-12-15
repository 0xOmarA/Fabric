import CoreText
import Foundation
import Testing

@testable import FabricTextLayout

struct BreakSuggestionsTests {
    @Test(arguments: [71, 245, 601])
    func groupedBreaksAgreeWithTheOriginalTypesetter(_ width: Int) throws {
        // Arrange
        let fragment = """
            <b>Proof</b> &amp; 👩🏽‍🚀. <code>ref/design_01</code> <i>Monday</i> <br>
            <a href="https://matrix.to/#/@lina:example.org">Lina</a> راجعي النسخة 🙂<br>
            <a href="https://example.org/folder/subfolder/item">仕様書</a> e\u{301} \t done<br>
            """
        let request = try LayoutFixtures.request(html: String(repeating: fragment, count: 32), width: width)
        let content = AttributedBuilder.content(for: request)
        let original = TextLayoutEngine.preparedText(for: request).attributedString
        let source = TypesettingSource(original, spans: content.spans, boundaries: GraphemeBoundaries(content.text))
        let plain = BreakSuggestions(original)

        // Act
        let paddedMatches = Self.matches(source.typesetter, width: Double(width))
        let plainMatches = Self.matches(plain, width: Double(width))

        // Assert
        #expect(source.typesetter.groupCount > 1)
        #expect(plain.groupCount > 1)
        #expect(paddedMatches)
        #expect(plainMatches)
    }

    @Test func aLongUnbrokenParagraphKeepsItsShapingContext() throws {
        // Arrange
        let request = try LayoutFixtures.request(plain: String(repeating: "A second look at the review. ", count: 72))

        // Act
        let prepared = TextLayoutEngine.preparedText(for: request)
        let suggestions = BreakSuggestions(prepared.attributedString)

        // Assert
        #expect(suggestions.groupCount == 1)
        #expect(Self.matches(suggestions, width: 240))
    }

    private static func matches(_ breaks: BreakSuggestions, width: Double) -> Bool {
        var start = 0
        let indent = 13.0
        while true {
            let next = CTTypesetterSuggestLineBreakWithOffset(breaks.full, start, width, indent)
            guard next > 0 else { return true }
            guard breaks.line(from: start, width: width, indent: indent) == next,
                breaks.cluster(from: start, width: width, indent: indent) == CTTypesetterSuggestClusterBreakWithOffset(breaks.full, start, width, indent)
            else { return false }
            start += next
        }
    }
}
