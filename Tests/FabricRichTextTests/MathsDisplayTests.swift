import FabricCore
import Testing

@testable import FabricRichText

/// What a maths element shows (ES 1.7.2, `instant_messaging.md`): Fabric renders no LaTeX, so the sender's fallback
/// whenever it shows anything, else the source; the timeline's text reads it that way, while the composer and the
/// plain projections read the source.
struct MathsDisplayTests {
    /// A fallback with text, an image or a pill is shown; one of only whitespace, line breaks or a rule is not, and
    /// the source is shown instead.
    @Test func fallbackIsShownExactlyWhenItShowsSomething() throws {
        // Arrange
        let source = UserText("x^2")
        let shows: [[RichInline]] = [
            [.text("x")], [.styled(.italic, [.text(" y ")])],
            [.inlineImage(try MxcUri("mxc://example.org/a"), alt: UserText(""), kind: .customEmote(title: nil))],
            [.mention(.roomNotification, [])],
        ]
        let showsNothing: [[RichInline]] = [[], [.text(" \n ")], [.lineBreak], [.styled(.bold, [.colored(.foreground(RGBColor(red: 255, green: 0, blue: 0)), [])])]]

        // Act
        let shown = shows.map { MathsDisplay.of(source: source, fallback: $0) }
        let replaced = showsNothing.map { MathsDisplay.of(source: source, fallback: $0) }
        let block = MathsDisplay.of(source: source, fallback: [.paragraph([.text("x2")])])
        let emptyBlock = MathsDisplay.of(source: source, fallback: [.rule, .paragraph([.text("  ")])])

        // Assert
        #expect(shown == shows.map { .fallback($0) })
        #expect(replaced == showsNothing.map { _ in .source(source) })
        #expect(block == .fallback([.paragraph([.text("x2")])]))
        #expect(emptyBlock == .source(source))
    }

    /// The timeline's visible text reads the fallback; the composer's visible text and every plain projection read
    /// the source (the VoiceOver label gives the LaTeX source, owner decision 16, answer 19).
    @Test func timelineTextReadsTheFallbackAndComposerAndProjectionsTheSource() {
        // Arrange
        let document = RichContent.document(html: #"area <span data-mx-maths="\pi r^2">πr<sup>2</sup></span>"#)
        let purposes: [ProjectionPurpose] = [
            .notification(Fixtures.vocabulary), .preview(Fixtures.vocabulary), .accessibility(Fixtures.vocabulary), .searchIndex, .export,
        ]

        // Act
        let shown = VisibleText.shown(of: document)
        let composer = VisibleText.of(document)
        let projections = purposes.map { Fixtures.project(document, $0) }

        // Assert
        #expect(shown == "area πr2")
        #expect(composer == "area \\pi r^2")
        #expect(projections == Array(repeating: "area \\pi r^2", count: purposes.count))
    }

    /// Block maths reads as its fallback blocks in the timeline's text, and an empty fallback reads as the source.
    @Test func blockMathsReadsItsFallbackBlocksOrItsSourceWhenEmpty() {
        // Arrange
        let withFallback = RichContent.document(html: #"<div data-mx-maths="a \over b"><p>a</p><p>b</p></div>"#)
        let empty = RichContent.document(html: #"<div data-mx-maths="c^2"></div>"#)

        // Act
        let shown = VisibleText.shown(of: withFallback)
        let emptyShown = VisibleText.shown(of: empty)

        // Assert
        #expect(shown == "a\nb")
        #expect(emptyShown == "c^2")
    }
}
