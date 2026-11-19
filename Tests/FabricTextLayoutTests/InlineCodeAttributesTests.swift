import CoreText
import Foundation
import Testing

@testable import FabricTextLayout

/// The code chip's layout-only advances leave the font and ink of every source character intact.
struct InlineCodeAttributesTests {
    /// The messages and column widths the comparison covers.
    static let examples: [Example] = [
        Example(html: "before <code>code</code> after"),
        Example(html: "before <code>alpha beta gamma delta epsilon zeta</code> after", width: 135, wrapsCode: true),
        Example(html: #"before <code>code</code> <a href="https://example.org">after</a>"#),
        Example(html: "before <code>code</code> <b>after</b>"),
        Example(html: "before <code>one</code>, <code>two</code> after"),
        Example(html: "before <code>code</code>"),
        Example(html: "قبل <code>code</code> بعد"),
        Example(html: "<ul><li>before <code>code</code> after</li></ul>"),
        Example(html: "<blockquote>before <code>code</code> after</blockquote>"),
    ]

    /// Compare the prepared runs with a plain typesetter over the same source attributes, including wrapped code.
    @Test(arguments: InlineCodeAttributesTests.examples)
    func paddingPreservesTheFontAndForegroundOfEverySourceCharacter(_ example: Example) throws {
        // Arrange
        let base = StyleSheet.standard
        let inks = TextInks(link: base.inks.link, mention: base.inks.mention, inlineCode: base.inks.mention)
        let sheet = StyleSheet(textSize: base.textSize, appearance: base.appearance, inks: inks)
        let request = try LayoutFixtures.request(html: example.html, width: example.width, style: sheet)

        // Act
        let padded = TextLayoutEngine.preparedText(for: request)
        let unpadded = Self.unpaddedLines(for: request, attributed: padded.attributedString)
        let actual = Self.attributes(in: padded.lines)
        let expected = Self.attributes(in: unpadded)

        // Assert
        #expect(actual == expected)
        #expect(actual.count == padded.attributedString.length)
        #expect(Self.runs(in: padded.lines).allSatisfy { (CTRunGetAttributes($0) as NSDictionary)[kCTForegroundColorFromContextAttributeName] as? Bool == true })
        #expect(padded.decorations.contains { $0.kind == .inlineCode })
        if example.wrapsCode {
            #expect((padded.decorations.first { $0.kind == .inlineCode }?.rects.count ?? 0) > 1)
        }
    }

    /// A line laid out from the original source string, with the code spans left out of the wrapping calculation.
    private static func unpaddedLines(for request: LayoutRequest, attributed: NSAttributedString) -> [PreparedLine] {
        /// The original paragraph and run data.
        let content = AttributedBuilder.content(for: request)
        /// The input for shaping with no layout-only chip edges.
        let plain = BuiltContent(text: content.text, paragraphs: content.paragraphs, runs: content.runs, spans: [])
        return Typesetter.typeset(
            attributed, content: plain, boundaries: GraphemeBoundaries(plain.text), width: Double(request.width.points),
            metrics: StyleMetrics(sheet: request.style)).lines
    }

    /// The actual Core Text runs in the supplied lines, including blank advances.
    private static func runs(in lines: [PreparedLine]) -> [CTRun] {
        lines.flatMap { CTLineGetGlyphRuns($0.line) as? [CTRun] ?? [] }
    }

    /// The font and foreground Core Text assigned to each original UTF-16 offset.
    private static func attributes(in lines: [PreparedLine]) -> [Int: DrawnAttributes] {
        lines.reduce(into: [:]) { result, line in
            for run in runs(in: [line]) {
                /// The string range Core Text assigned to this run.
                let range = CTRunGetStringRange(run)
                /// The run's source offsets. Blank advances have equal source endpoints.
                let source = line.sourceOffset(at: range.location)..<line.sourceOffset(at: range.location + range.length)
                /// The actual font and foreground of the run.
                let attributes = DrawnAttributes(run)
                for offset in source {
                    result[offset] = attributes
                }
            }
        }
    }

    /// One comparison of padded and unpadded layout.
    struct Example: Sendable {
        /// The message's formatted body.
        let html: String
        /// The text width.
        let width: Int
        /// Whether the code itself must span more than one line.
        let wrapsCode: Bool

        /// A message and its wrap width.
        init(html: String, width: Int = 600, wrapsCode: Bool = false) {
            self.html = html
            self.width = width
            self.wrapsCode = wrapsCode
        }
    }
}

/// What one Core Text run draws with.
private struct DrawnAttributes: Equatable {
    /// The concrete face selected by Core Text.
    let face: String?
    /// The size Core Text draws at.
    let size: CGFloat?
    /// The named ink, or nil for the caller's body ink.
    let foreground: CGColor?

    /// Reads the font and ink from the glyph run.
    init(_ run: CTRun) {
        /// The font resolved for the run's glyphs.
        let font = CoreTextBridge.font(of: run)
        face = font.map { CTFontCopyPostScriptName($0) as String }
        size = font.map(CTFontGetSize)
        foreground = CoreTextBridge.namedColor(of: run)
    }
}
