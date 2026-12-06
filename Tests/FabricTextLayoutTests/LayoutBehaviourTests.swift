import CoreText
import FabricCore
import FabricRichText
import Foundation
import Testing

@testable import FabricTextLayout

/// How documents are placed: wrapping, direction, indents, tab stops, block decorations, `details`, large emoji and
/// inline images (ES 1.7.2, 1.7.5, 1.7.8).
///
/// Weaker oracle: no third-party counterpart lays out text (ES 4.2); the expectations are the geometry the design
/// states (indents, flush-right right-to-left paragraphs, image limits) checked on Core Text's actual output.
struct LayoutBehaviourTests {
    /// The HTML reader already consumed the closing newline of a pre. An additional authored one is a code line.
    @Test func codeKeepsAuthoredFinalLineBreak() throws {
        // Arrange
        let request = try LayoutFixtures.request(html: "<pre><code>one\n\n</code></pre><p>next</p>")

        // Act
        let prepared = TextLayoutEngine.preparedText(for: request)

        // Assert
        #expect(prepared.attributedString.string.contains("one\u{2028}"))
    }

    /// An intentional additional blank line occupies a line of the message's actual text size.
    @Test func explicitBlankParagraphsReserveBodyLines() throws {
        // Arrange
        let short = try LayoutFixtures.request(html: "<ol><li>First</li></ol><p>Next</p>")
        let longer = try LayoutFixtures.request(html: "<ol><li>First</li></ol><p><br></p><p><br></p><p>Next</p>")

        // Act
        let compact = TextLayoutEngine.preparedText(for: short)
        let expanded = TextLayoutEngine.preparedText(for: longer)

        // Assert
        #expect(expanded.size.height - compact.size.height == 2 * StyleMetrics(sheet: longer.style).lineHeight)
    }

    /// A long paragraph wraps into more lines in a narrower column, its height grows with the line count, and no
    /// line's visible glyphs run past the column.
    @Test func narrowerColumnWrapsIntoMoreLinesThatFitTheColumn() throws {
        // Arrange
        let text = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 12)
        let wide = try LayoutFixtures.request(plain: text, width: 600)
        let narrow = try LayoutFixtures.request(plain: text, width: 200)

        // Act
        let wideText = TextLayoutEngine.preparedText(for: wide)
        let narrowText = TextLayoutEngine.preparedText(for: narrow)

        // Assert
        #expect(narrowText.lines.count > wideText.lines.count)
        #expect(narrowText.size.height > wideText.size.height)
        #expect(narrowText.lines.allSatisfy { $0.origin.x + $0.metrics.width - CTLineGetTrailingWhitespaceWidth($0.line) <= 200.5 })
        #expect(wideText.lines.allSatisfy { $0.origin.x + $0.metrics.width - CTLineGetTrailingWhitespaceWidth($0.line) <= 600.5 })
    }

    /// Lines are stacked without overlap and the height is the bottom of the last line rounded up to the half point, a
    /// 2x display's pixel.
    @Test func linesStackDownwardsAndHeightCoversTheLastLine() throws {
        // Arrange
        let request = try LayoutFixtures.request(html: LayoutFixtures.varied[4], width: 160)

        // Act
        let prepared = TextLayoutEngine.preparedText(for: request)

        // Assert
        let tops = prepared.lines.map(\.top)
        #expect(prepared.lines.count > 4)
        #expect(zip(prepared.lines, prepared.lines.dropFirst()).allSatisfy { $0.bottom <= $1.top + 0.001 })
        #expect(tops == tops.sorted())
        let bottom = prepared.lines.last?.bottom ?? 0
        #expect(prepared.size.height * 2 == (prepared.size.height * 2).rounded(), "\(prepared.size.height)")
        #expect(prepared.size.height >= bottom - 0.000_001 && prepared.size.height - bottom < 0.5, "\(prepared.size.height) for \(bottom)")
    }

    /// A Hebrew paragraph is flush right and an English one flush left, each paragraph by its own first strong
    /// character.
    @Test func rightToLeftParagraphIsFlushRightAndLeftToRightFlushLeft() throws {
        // Arrange
        let request = try LayoutFixtures.request(html: "<p>שלום עולם and some English</p><p>English first, then עברית</p>", width: 600)

        // Act
        let prepared = TextLayoutEngine.preparedText(for: request)

        // Assert
        let hebrew = try #require(prepared.lines.first)
        let english = try #require(prepared.lines.last)
        #expect(prepared.lines.count == 2)
        #expect(abs(hebrew.origin.x + hebrew.metrics.width - CTLineGetTrailingWhitespaceWidth(hebrew.line) - 600) < 1)
        #expect(hebrew.origin.x > 300)
        #expect(english.origin.x == 0)
    }

    /// A transcript's common edge moves a mixed-language line and its quote bar without reordering the glyphs.
    @Test func transcriptAlignmentKeepsTheShapedReadingOrder() throws {
        // Arrange
        let natural = try LayoutFixtures.request(html: "<blockquote><p>English, then עברית!</p></blockquote>", width: 420)
        let mirrored = LayoutRequest(
            document: natural.document, width: natural.width, style: natural.style, names: natural.names,
            details: natural.details, alignmentDirection: .rightToLeft)
        // Act
        let ordinary = TextLayoutEngine.preparedText(for: natural)
        let aligned = TextLayoutEngine.preparedText(for: mirrored)
        let first = try #require(ordinary.lines.first)
        let next = try #require(aligned.lines.first)

        // Assert
        #expect(first.range == next.range && first.metrics.width == next.metrics.width)
        #expect(next.origin.x > first.origin.x)
        let quote = try #require(aligned.decorations.first { $0.kind == .quoteBar }?.rects.first)
        #expect(quote.x > 200)
    }

    /// A list item's marker sits at the list's indent, its text starts at the tab stop one list step further in,
    /// and its wrapped lines start there too.
    @Test func listItemTextAndContinuationLinesAlignAfterTheMarker() throws {
        // Arrange
        let request = try LayoutFixtures.request(
            html: "<ul><li>alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu</li></ul>", width: 200)
        let step = StyleMetrics(sheet: .standard).listStep

        // Act
        let prepared = TextLayoutEngine.preparedText(for: request)

        // Assert
        let first = try #require(prepared.lines.first)
        let textStart = try #require(prepared.selectionRects(for: prepared.snapped(2..<3)).first)
        let marker = try #require(prepared.selectionRects(for: prepared.snapped(0..<1)).first)
        #expect(prepared.lines.count > 1)
        #expect(first.origin.x == 0)
        #expect(marker.x < step)
        #expect(abs(textStart.x - step) < 0.5)
        #expect(prepared.lines.dropFirst().allSatisfy { $0.origin.x == step })
    }

    /// Table cells start at equal column stops after the row's indent, and header cells are in bold.
    @Test func tableCellsStartAtEqualColumnStops() throws {
        // Arrange
        let request = try LayoutFixtures.request(html: "<table><tr><th>aa</th><th>bb</th><th>cc</th></tr></table>", width: 600)

        // Act
        let prepared = TextLayoutEngine.preparedText(for: request)

        // Assert
        let second = try #require(prepared.selectionRects(for: prepared.snapped(3..<4)).first)
        let third = try #require(prepared.selectionRects(for: prepared.snapped(6..<7)).first)
        let font = try #require(LayoutFixtures.runAttribute(kCTFontAttributeName, at: 0, in: prepared))
        let bold = LayoutResources.font(for: FontKey(family: .text, weight: .bold, slant: .upright, size: StyleMetrics(sheet: .standard).base))
        #expect(prepared.lines.count == 1)
        #expect(abs(second.x - 200) < 0.5)
        #expect(abs(third.x - 400) < 0.5)
        #expect(CFEqual(font as AnyObject, bold))
    }

    /// A closed `details` block shows only its summary line; opening it through the identifier of its disclosure
    /// region adds the body's lines.
    @Test func detailsBodyAppearsOnlyWhenItsDisclosureIsOpened() throws {
        // Arrange
        let html = "<details><summary>Logs</summary><p>first line of the body</p><p>second line</p></details>"
        let closed = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html))
        let region = try #require(closed.interactiveRegions.first)
        guard case .disclosure(let id) = region.target else {
            Issue.record("the summary is not a disclosure region: \(region.target)")
            return
        }

        // Act
        let opened = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html, details: .expanded([id])))

        // Assert
        #expect(closed.lines.count == 1)
        #expect(closed.text(in: region.range) == "\u{25B8} Logs")
        #expect(opened.lines.count == 3)
        #expect(opened.text(in: opened.fullRange).hasPrefix("\u{25BE} Logs\nfirst line"))
        #expect(opened.lines.dropFirst().allSatisfy { $0.origin.x > 0 })
    }

    /// Opening an outer `details` block does not renumber the blocks and spoilers after it, so an identifier taken
    /// from a closed layout still names the same block once another one opens.
    @Test func openingADetailsBlockKeepsLaterIdentifiersStable() throws {
        // Arrange
        let html = """
            <details><summary>A</summary><details><summary>B</summary>b</details><span data-mx-spoiler>s1</span></details>\
            <details><summary>C</summary>c</details><span data-mx-spoiler>s2</span>
            """
        let closed = TextLayoutEngine.measurement(of: try LayoutFixtures.request(html: html))

        // Act
        let opened = TextLayoutEngine.measurement(of: try LayoutFixtures.request(html: html, details: .expanded([DetailsID(ordinal: 0)])))

        // Assert
        #expect(closed.interactiveRegions.map(\.target) == [.disclosure(DetailsID(ordinal: 0)), .disclosure(DetailsID(ordinal: 2)), .spoiler(SpoilerID(ordinal: 1))])
        #expect(
            opened.interactiveRegions.map(\.target) == [
                .disclosure(DetailsID(ordinal: 0)), .disclosure(DetailsID(ordinal: 1)), .spoiler(SpoilerID(ordinal: 0)),
                .disclosure(DetailsID(ordinal: 2)), .spoiler(SpoilerID(ordinal: 1)),
            ])
    }

    /// An emoji-only message is laid out in the emoji font at the large size, taller than the same emoji next to a
    /// word.
    @Test func emojiOnlyMessageIsLaidOutLarge() throws {
        // Arrange
        let large = try LayoutFixtures.request(plain: "\u{1F389}\u{1F389}")
        let inline = try LayoutFixtures.request(plain: "\u{1F389}\u{1F389} ok")

        // Act
        let largeText = TextLayoutEngine.preparedText(for: large)
        let inlineText = TextLayoutEngine.preparedText(for: inline)

        // Assert
        let font = try #require(LayoutFixtures.runAttribute(kCTFontAttributeName, at: 0, in: largeText))
        let emoji = LayoutResources.font(for: FontKey(family: .emoji, weight: .regular, slant: .upright, size: StyleMetrics(sheet: .standard).largeEmojiSize))
        #expect(CFEqual(font as AnyObject, emoji))
        #expect(largeText.size.height == 34)
        #expect(inlineText.size.height < largeText.size.height)
        #expect(largeText.lines.count == 1)
    }

    /// A square custom emoji declared at 64 px is scaled down to two line heights; a wide one keeps its declared
    /// 20 px height and is limited in width; one without a size takes one line height square.
    @Test func customEmojiReserveAtMostTwoLineHeights() throws {
        // Arrange
        let html = """
            a <img src="mxc://x.org/square" alt=":sq:" width="64" height="64"> b <img src="mxc://x.org/wide" alt=":w:" width="300" height="20"> \
            c <img src="mxc://x.org/bare" alt=":b:">
            """
        let line = StyleMetrics(sheet: .standard).inlineObjectLineHeight

        // Act
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html))

        // Assert
        let slots = prepared.decorations.compactMap { decoration -> LayoutRect? in
            guard case .inlineImage = decoration.kind else {
                return nil
            }
            return decoration.rects.first
        }
        let baseline = try #require(prepared.lines.first).origin.y
        #expect(slots.count == 3)
        #expect(slots.map { $0.height.rounded() } == [(2 * line).rounded(), 20, line.rounded()])
        #expect(abs((slots.first?.width ?? 0) - 2 * line) < 0.01)
        #expect(abs((slots.dropFirst().first?.width ?? 0) - 8 * line) < 0.01)
        #expect(slots.allSatisfy { abs($0.maxY - baseline) < 0.01 })
    }

    /// Nested quotes draw one bar per level, each running through every paragraph of its quote; a code block gets
    /// one background over its three lines; a rule reserves space between its neighbours.
    @Test func quotesCodeBlocksAndRulesGetBlockDecorations() throws {
        // Arrange
        let html = LayoutFixtures.varied[7] + LayoutFixtures.varied[6] + "<hr><p>end</p>"
        let metrics = StyleMetrics(sheet: .standard)

        // Act
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html))

        // Assert
        let bars = prepared.decorations.filter { $0.kind == .quoteBar }.flatMap(\.rects)
        let code = prepared.decorations.filter { $0.kind == .codeBlock }.flatMap(\.rects)
        let rule = try #require(prepared.decorations.first { $0.kind == .rule }?.rects.first)
        let end = try #require(prepared.lines.last)
        #expect(bars.map(\.x).sorted() == [0, metrics.quoteStep, 2 * metrics.quoteStep])
        #expect(bars.sorted { $0.x < $1.x }.map(\.height) == bars.sorted { $0.x < $1.x }.map(\.height).sorted(by: >))
        #expect(code.count == 1)
        #expect(prepared.lines.filter { line in code.contains { abs($0.y - line.top) < 0.01 || (line.top > $0.y && line.bottom <= $0.maxY + 0.01) } }.count == 3)
        #expect(rule.y < end.top)
        #expect(rule.y > (code.first?.maxY ?? 0))
    }

    /// Each code block's copy button copies that block's code as written, its lines joined by newlines and nothing of
    /// the text around it.
    @Test func codeBlocksCarryTheCodeTheirCopyButtonCopies() throws {
        // Arrange
        let html = "<p>before</p><pre><code>let x = 1\n\tlet y = 2</code></pre><p>between</p><pre><code>z</code></pre>"

        // Act
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html, width: 400))

        // Assert
        #expect(prepared.codeBlocks.map(\.code) == ["let x = 1\n\tlet y = 2", "z"])
    }

    /// A code block is Slack's box (`rich-content/002`, `008`): 12 pt Roboto Mono on 18 pt lines, 8 pt of padding inside its
    /// 1 pt edge on all four sides, the box the full column wide; a one-line block is 36 pt tall, a long line wraps 8 pt before
    /// the trailing edge, and the box adds its padding to the text's height instead of reaching into the text around it.
    @Test func codeBlockIsSlacksPaddedBox() throws {
        // Arrange
        let long = String(repeating: "let value = compute(value) ", count: 12)
        let html = "<p>before</p><pre><code>let x = 1</code></pre><pre><code>\(long)</code></pre><p>after</p>"

        // Act
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html, width: 400))

        // Assert
        let boxes = prepared.decorations.filter { $0.kind == .codeBlock }.flatMap(\.rects)
        try #require(boxes.count == 2)
        let (one, wrapped) = (boxes[0], boxes[1])
        let oneLine = try #require(prepared.lines.first { $0.top >= one.y && $0.bottom <= one.maxY })
        let wrappedLines = prepared.lines.filter { $0.top >= wrapped.y && $0.bottom <= wrapped.maxY }
        let before = try #require(prepared.lines.first)
        let after = try #require(prepared.lines.last)
        let font = try #require(LayoutFixtures.runAttribute(kCTFontAttributeName, at: (prepared.attributedString.string as NSString).range(of: "let x").location, in: prepared))
        #expect(CTFontGetSize(font as! CTFont) == 12)
        #expect(one.x == 0 && one.width == 400)
        #expect(one.height == 36)
        #expect(oneLine.origin.x == 9)
        #expect(abs(oneLine.top - (one.y + 9)) < 0.01)
        #expect(abs(oneLine.bottom - (one.maxY - 9)) < 0.01)
        #expect(wrappedLines.count > 1)
        #expect(wrappedLines.allSatisfy { $0.origin.x + $0.metrics.width - Double(CTLineGetTrailingWhitespaceWidth($0.line)) <= 400 - 8 + 0.01 })
        #expect(abs(wrapped.height - (18 + 18 * Double(wrappedLines.count))) < 0.01)
        #expect(before.bottom <= one.y)
        #expect(after.top >= wrapped.maxY)
    }

    /// Pills follow Slack's (`rich-content/002`, `messages/024`): a person's in the sheet's mention ink at the body's
    /// weight, which is not the link ink; `@room`, as Slack's @here, bold in the text's own ink (the context's fill, no
    /// colour of its own).
    @Test func roomPillIsBoldInTheTextsInkAndAPersonsIsMentionBlue() throws {
        // Arrange
        let alice = try UserId("@alice:example.org")
        let document = RichDocument(blocks: [
            .paragraph([.mention(.user(alice), [.text(UserText("Alice"))]), .text(UserText(" and ")), .mention(.roomNotification, [.text(UserText("@room"))])])
        ])
        let names = TableMentionNames(users: [alice.rawValue: "Alice"])
        let request = LayoutRequest(document: document, width: try LayoutWidth(points: 600), style: .standard, names: names, details: .allCollapsed)

        // Act
        let prepared = TextLayoutEngine.preparedText(for: request)
        let string = prepared.attributedString.string as NSString
        let person = string.range(of: "Alice").location
        let room = string.range(of: "@room").location

        // Assert
        let personColour = LayoutFixtures.runAttribute(kCTForegroundColorAttributeName, at: person, in: prepared)
        let roomColour = LayoutFixtures.runAttribute(kCTForegroundColorAttributeName, at: room, in: prepared)
        let personFont = try #require(LayoutFixtures.runAttribute(kCTFontAttributeName, at: person, in: prepared))
        let roomFont = try #require(LayoutFixtures.runAttribute(kCTFontAttributeName, at: room, in: prepared))
        #expect(personColour.map { CFEqual($0 as AnyObject, StyleMetrics(sheet: .standard).mentionColor) } == true)
        #expect(!CFEqual(StyleMetrics(sheet: .standard).mentionColor, StyleMetrics(sheet: .standard).linkColor))
        #expect(roomColour == nil)
        #expect(!CTFontGetSymbolicTraits(personFont as! CTFont).contains(.traitBold))
        #expect(CTFontGetSymbolicTraits(roomFont as! CTFont).contains(.traitBold))
    }

    /// A strikethrough line crosses its text above the baseline, and links carry the appearance's link colour
    /// while plain text takes the drawing context's colour.
    @Test func strikethroughAndColoursFollowTheStyle() throws {
        // Arrange
        let html = "<del>gone</del> <a href=\"https://example.org\">link</a>"
        let dark = StyleSheet(textSize: try TextSize(points: 13), appearance: .dark)

        // Act
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html, style: dark))

        // Assert
        let strike = try #require(prepared.decorations.first { $0.kind == .strikethrough }?.rects.first)
        let line = try #require(prepared.lines.first)
        let linkColor = try #require(LayoutFixtures.runAttribute(kCTForegroundColorAttributeName, at: 6, in: prepared))
        let context = LayoutFixtures.runAttribute(kCTForegroundColorFromContextAttributeName, at: 0, in: prepared)
        #expect(strike.maxY < line.origin.y)
        #expect(strike.y > line.top)
        #expect(CFEqual(linkColor as AnyObject, StyleMetrics(sheet: dark).linkColor))
        #expect((context as? Bool) == true)
    }

    /// A larger text size makes the same document taller, and a style change changes the revision.
    @Test func largerTextSizeIsTallerAndChangesTheRevision() throws {
        // Arrange
        let large = StyleSheet(textSize: try TextSize(points: 24), appearance: .light)

        // Act
        let standard = TextLayoutEngine.measurement(of: try LayoutFixtures.request(html: LayoutFixtures.typicalMessage))
        let bigger = TextLayoutEngine.measurement(of: try LayoutFixtures.request(html: LayoutFixtures.typicalMessage, style: large))

        // Assert
        #expect(bigger.height > standard.height)
        #expect(large.revision != StyleSheet.standard.revision)
        #expect(StyleSheet(textSize: .standard, appearance: .light).revision == StyleSheet.standard.revision)
    }

    /// A document with no content lays out to no lines and no height.
    @Test func emptyDocumentHasNoLinesAndNoHeight() throws {
        // Arrange
        let request = try LayoutFixtures.request(html: "<p></p><script>x</script>")

        // Act
        let measurement = TextLayoutEngine.measurement(of: request)

        // Assert
        #expect(measurement == TextMeasurement(height: 0, lineCount: 0, interactiveRegions: []))
    }

    /// A list with `start="5"` numbers its items 5 and 6, never from one (`instant_messaging.md`: a client that
    /// renders `ol` MUST honour `start`).
    @Test func orderedListMarkersCountFromStart() throws {
        // Arrange
        let request = try LayoutFixtures.request(html: "<ol start=\"5\"><li>a</li><li>b</li></ol>")

        // Act
        let prepared = TextLayoutEngine.preparedText(for: request)

        // Assert
        let string = prepared.attributedString.string
        #expect(string.contains("5.\ta"))
        #expect(string.contains("6.\tb"))
        #expect(!string.contains("1."))
    }

    /// A list without `start` numbers its items from one.
    @Test func orderedListWithoutStartCountsFromOne() throws {
        // Arrange
        let request = try LayoutFixtures.request(html: "<ol><li>a</li><li>b</li></ol>")

        // Act
        let prepared = TextLayoutEngine.preparedText(for: request)

        // Assert
        #expect(prepared.attributedString.string.contains("1.\ta"))
        #expect(prepared.attributedString.string.contains("2.\tb"))
    }

    /// A negative start counts up through zero.
    @Test func orderedListNegativeAndZeroStart() throws {
        // Arrange
        let request = try LayoutFixtures.request(html: "<ol start=\"-2\"><li>a</li><li>b</li><li>c</li></ol>")

        // Act
        let prepared = TextLayoutEngine.preparedText(for: request)

        // Assert
        let string = prepared.attributedString.string
        #expect(string.contains("-2.\ta"))
        #expect(string.contains("-1.\tb"))
        #expect(string.contains("0.\tc"))
    }

    /// A start at the top of the nine-digit range numbers every later item with the range's end instead of trapping.
    @Test func orderedListStartAtTheUpperBoundClampsInsteadOfOverflowing() throws {
        // Arrange
        let request = try LayoutFixtures.request(html: "<ol start=\"999999999\"><li>a</li><li>b</li></ol>")

        // Act
        let prepared = TextLayoutEngine.preparedText(for: request)

        // Assert
        let string = prepared.attributedString.string
        #expect(string.contains("999999999.\ta"))
        #expect(string.contains("999999999.\tb"))
        #expect(!string.contains("1000000000"))
    }

    /// A `start` that is not a number numbers the list from one.
    @Test func unreadableStartCountsFromOne() throws {
        // Arrange
        let request = try LayoutFixtures.request(html: "<ol start=\"abc\"><li>a</li><li>b</li></ol>")

        // Act
        let prepared = TextLayoutEngine.preparedText(for: request)

        // Assert
        #expect(prepared.attributedString.string.contains("1.\ta"))
        #expect(prepared.attributedString.string.contains("2.\tb"))
    }

    /// A list inside an item of another keeps its own start, and the outer list continues from its own.
    @Test func nestedOrderedListKeepsItsOwnStart() throws {
        // Arrange
        let request = try LayoutFixtures.request(
            html: "<ol start=\"7\"><li>x<ol start=\"3\"><li>p</li><li>q</li></ol></li><li>y</li></ol>")

        // Act
        let prepared = TextLayoutEngine.preparedText(for: request)

        // Assert
        let markers = prepared.attributedString.string.split(whereSeparator: \.isNewline).compactMap { line in
            line.split(separator: "\t").first.map(String.init)
        }
        #expect(markers == ["7.", "3.", "4.", "8."])
    }
}
