import FabricCore
import FabricRichText
import Testing

@testable import FabricUI

/// A folded result's message as Slack's result card writes it (`surfaces/search-code-0.png`): its lines joined by
/// " … ", code lines as inline code, quote bars dropped, a list as its first item.
struct SearchFragmentsTests {
    /// The plain words of `document`'s blocks.
    static func words(_ document: RichDocument) -> [String] {
        document.blocks.map { block in
            switch block {
            case .paragraph(let inlines): text(inlines)
            case .list(_, let items): "• " + items.map { $0.map { words(RichDocument(blocks: [$0])).joined() }.joined() }.joined()
            default: "?"
            }
        }
    }

    /// The plain words of `inlines`.
    static func text(_ inlines: [RichInline]) -> String {
        inlines.map { inline in
            switch inline {
            case .text(let text): text.revealForDisplay()
            case .styled(_, let children): "[" + text(children) + "]"
            default: "?"
            }
        }.joined()
    }

    /// Paragraph lines, a quote and a code block run on as one paragraph, code with each run of spaces as one; the first list
    /// breaks it with its first item, and a later list drops out.
    @Test func linesRunOnJoinedAndAListStandsAsItsFirstItem() {
        // Arrange
        let quoted = RichContent.document(html: "<p>Quotes:</p><blockquote><p>A quoted line<br>second</p></blockquote><pre><code>let a = 1\n\nlet b = 2</code></pre><p>after</p>")
        let listed = RichContent.document(html: "<p><strong>Lists</strong></p><ul><li>Top level</li><li>two</li></ul>")
        let single = RichContent.document(html: "<p>Just this</p>")
        let twoLists = RichContent.document(html: "<p>Lists</p><ul><li>Only item</li></ul><ol><li>First ordered</li></ol><pre><code>    indented\n\tline</code></pre>")

        // Act
        let shown = [quoted, listed, single, twoLists].map { Self.words(SearchFragments.joined($0)) }

        // Assert
        #expect(shown[0] == ["Quotes: … A quoted line … second … [let a = 1] … [let b = 2] … after"])
        #expect(shown[1] == ["[Lists]", "• Top level …"])
        #expect(shown[2] == ["Just this"])
        #expect(shown[3] == ["Lists", "• Only item …", "[ indented] … [ line]"])
    }
}
