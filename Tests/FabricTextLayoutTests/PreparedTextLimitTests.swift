import FabricCore
import FabricRichText
import Foundation
import Testing

@testable import FabricTextLayout

/// A prepared text cut after its first lines (the Pins tab's cards, DESIGN.md 3.13.7): the lines after the cut, and
/// the links, decorations and formulas below it, are gone; a box reaching past it is cut at it; the height ends at the
/// last kept line; a text with no more lines than the limit is itself.
struct PreparedTextLimitTests {
    /// Four paragraphs and a code block of two lines, a link in the last paragraph: cut after three lines, the text
    /// keeps three lines and their height, the link's region and the code block's box are gone; cut after five, the code
    /// block's box is cut at the fifth line's bottom.
    @Test func linesBelowTheCutAndWhatTheyCarryAreGone() throws {
        // Arrange
        let html = #"<p>one</p><p>two</p><p>three</p><p>four <a href="mailto:ava@example.org">link</a></p><pre><code>let a = 1\#nlet b = 2</code></pre>"#
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html))

        // Act
        let three = prepared.limited(toLines: 3)
        let five = prepared.limited(toLines: 5)
        let all = prepared.limited(toLines: prepared.lines.count)

        // Assert
        #expect(prepared.lines.count == 6)
        #expect(three.lines.count == 3)
        #expect(three.size.height == prepared.lines[2].bottom)
        #expect(three.interactiveRegions.isEmpty)
        #expect(!prepared.interactiveRegions.isEmpty)
        #expect(!three.decorations.contains { $0.kind == .codeBlock })
        let box = try #require(five.decorations.first { $0.kind == .codeBlock })
        #expect(box.rects.allSatisfy { $0.maxY <= prepared.lines[4].bottom + 0.001 })
        #expect(five.interactiveRegions.count == prepared.interactiveRegions.count)
        #expect(all === prepared)
    }
}
