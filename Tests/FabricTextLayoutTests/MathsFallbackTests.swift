import CoreText
import FabricCore
import FabricRichText
import Foundation
import Testing

@testable import FabricTextLayout

/// Maths (`data-mx-maths`, ES 1.7.2): a formula the typesetter cannot set (W12.6) draws the sender's HTML fallback,
/// as `instant_messaging.md` asks of a client that cannot render the syntax, and the LaTeX source in monospace only
/// when the fallback shows nothing. Every source here holds a command the typesetter does not know.
///
/// Oracle: the specification's own example (`instant_messaging.md`, the `data-mx-maths` example) and the rule in
/// `MathsDisplay`, checked on the built string and the fonts Core Text typeset.
struct MathsFallbackTests {
    /// The specification's inline example, with a command the typesetter does not know added, draws its fallback, with
    /// the italic `x` in an italic font, and none of the LaTeX source.
    @Test func inlineMathsShowsTheSendersFallback() throws {
        // Arrange
        let html = """
            This is an equation: <span data-mx-maths="\\sin(x)=\\frac{a}{b}\\label{eq}">sin(<i>x</i>)=<sup><i>a</i></sup>/<sub><i>b</i></sub></span>
            """
        let italic = LayoutResources.font(for: FontKey(family: .text, weight: .regular, slant: .italic, size: StyleMetrics(sheet: .standard).base))

        // Act
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html))

        // Assert
        let string = prepared.attributedString.string
        let x = try #require(string.range(of: "sin(x)")).lowerBound.utf16Offset(in: string) + 4
        let font = try #require(LayoutFixtures.runAttribute(kCTFontAttributeName, at: x, in: prepared))
        #expect(string.contains("sin(x)=a/b"))
        #expect(!string.contains("\\frac"))
        #expect(!string.contains("\\sin"))
        #expect(CFEqual(font as AnyObject, italic))
    }

    /// A maths block draws its fallback blocks in the body font: no code block background and no source.
    @Test func blockMathsShowsItsFallbackBlocks() throws {
        // Arrange
        let html = "<div data-mx-maths=\"x^2\\tag{1}\">x<sup>2</sup></div>"
        let body = LayoutResources.font(for: FontKey(family: .text, weight: .regular, slant: .upright, size: StyleMetrics(sheet: .standard).base))

        // Act
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html))

        // Assert
        let font = try #require(LayoutFixtures.runAttribute(kCTFontAttributeName, at: 0, in: prepared))
        #expect(prepared.attributedString.string.contains("x2"))
        #expect(!prepared.attributedString.string.contains("x^2"))
        #expect(!prepared.decorations.contains { $0.kind == .codeBlock })
        #expect(CFEqual(font as AnyObject, body))
    }

    /// Maths whose fallback is empty, inline or block, draws its source in monospace, so the message is never blank;
    /// the block keeps the code block's size and background.
    @Test func mathsWithAnEmptyFallbackShowsItsSourceInMonospace() throws {
        // Arrange
        let inlineHTML = "<span data-mx-maths=\"\\hbox{x^2}\"></span>"
        let blockHTML = "<div data-mx-maths=\"\\vbox{y^3}\"> </div>"
        let mono = LayoutResources.font(for: FontKey(family: .monospace, weight: .regular, slant: .upright, size: StyleMetrics(sheet: .standard).base))
        let blockMono = LayoutResources.font(for: FontKey(family: .monospace, weight: .regular, slant: .upright, size: StyleMetrics(sheet: .standard).codeSize))

        // Act
        let inline = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: inlineHTML))
        let block = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: blockHTML))

        // Assert
        let inlineFont = try #require(LayoutFixtures.runAttribute(kCTFontAttributeName, at: 0, in: inline))
        let blockFont = try #require(LayoutFixtures.runAttribute(kCTFontAttributeName, at: 0, in: block))
        #expect(inline.attributedString.string.contains("x^2"))
        #expect(block.attributedString.string.contains("y^3"))
        #expect(CFEqual(inlineFont as AnyObject, mono))
        #expect(CFEqual(blockFont as AnyObject, blockMono))
        #expect(block.decorations.contains { $0.kind == .codeBlock })
    }

    /// A spoiler inside a maths fallback is drawn, so it is counted: it and the spoiler after the maths get the
    /// ordinals 0 and 1, each a region over its own text.
    @Test func spoilerInsideMathsFallbackIsCountedAndRevealable() throws {
        // Arrange
        let html = "<span data-mx-maths=\"\\color{red}y\"><span data-mx-spoiler>a</span></span> <span data-mx-spoiler>b</span>"

        // Act
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html))

        // Assert
        let regions = prepared.interactiveRegions
        #expect(regions.map(\.target) == [.spoiler(SpoilerID(ordinal: 0)), .spoiler(SpoilerID(ordinal: 1))])
        #expect(regions.map { prepared.text(in: $0.range) } == ["a", "b"])
        #expect(
            prepared.decorations.filter {
                if case .spoiler = $0.kind { true } else { false }
            }.map(\.kind) == [.spoiler(SpoilerID(ordinal: 0)), .spoiler(SpoilerID(ordinal: 1))])
    }

    /// The spoilers in maths fallbacks inside a closed `details` block (a maths block, a maths span and a maths
    /// block in a table cell) are counted while the block is closed, so the spoiler after it keeps the ordinal it has
    /// once the block opens.
    @Test func spoilersInMathsFallbacksOfAClosedDetailsBlockKeepLaterOrdinals() throws {
        // Arrange
        let html = """
            <details><summary>S</summary><div data-mx-maths="\\label{p}"><span data-mx-spoiler>a</span></div>\
            <p><span data-mx-maths="\\label{q}"><span data-mx-spoiler>b</span></span></p>\
            <table><tr><td><div data-mx-maths="\\label{r}"><span data-mx-spoiler>c</span></div></td></tr></table></details>\
            <span data-mx-spoiler>d</span>
            """
        let closedRequest = try LayoutFixtures.request(html: html)
        let openRequest = try LayoutFixtures.request(html: html, details: .expanded([DetailsID(ordinal: 0)]))

        // Act
        let closed = TextLayoutEngine.preparedText(for: closedRequest)
        let opened = TextLayoutEngine.preparedText(for: openRequest)

        // Assert
        let closedSpoilers = closed.interactiveRegions.filter { if case .spoiler = $0.target { true } else { false } }
        let openSpoilers = opened.interactiveRegions.filter { if case .spoiler = $0.target { true } else { false } }
        #expect(closedSpoilers.map(\.target) == [.spoiler(SpoilerID(ordinal: 3))])
        #expect(closedSpoilers.map { closed.text(in: $0.range) } == ["d"])
        #expect(openSpoilers.map(\.target) == (0...3).map { .spoiler(SpoilerID(ordinal: $0)) })
        #expect(openSpoilers.map { opened.text(in: $0.range) } == ["a", "b", "c", "d"])
    }

    /// A table cell holding a maths block shows the fallback; a cell whose maths has an empty fallback shows the
    /// source as inline code.
    @Test func mathsInATableCellShowsTheFallback() throws {
        // Arrange
        let html = """
            <table><tr><td>a</td><td><div data-mx-maths="x^2\\tag{a}">x<sup>2</sup></div></td><td><div data-mx-maths="\\hbox{z_1}"></div></td></tr></table>
            """

        // Act
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html))

        // Assert
        let string = prepared.attributedString.string
        let code = try #require(prepared.decorations.first { $0.kind == .inlineCode })
        let source = try #require(string.range(of: "\\hbox{z_1}"))
        let sourceRect = try #require(
            prepared.selectionRects(for: prepared.snapped(source.lowerBound.utf16Offset(in: string)..<source.upperBound.utf16Offset(in: string))).first)
        #expect(string.hasPrefix("a\tx2\t\\hbox{z_1}"))
        #expect(!string.contains("x^2"))
        #expect(prepared.decorations.filter { $0.kind == .inlineCode }.count == 1)
        #expect(code.rects.contains { abs(sourceRect.x - $0.x - 4) < 0.5 })
    }
}
