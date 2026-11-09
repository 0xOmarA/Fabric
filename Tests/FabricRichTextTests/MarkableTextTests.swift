import FabricCore
import Foundation
import Testing

@testable import FabricRichText

/// The text a timeline row draws as plain text, which a keyword alert's marked words come from (`MarkableText`,
/// `messages/025`): only what the row draws as its own characters, a line at a time.
struct MarkableTextTests {
    /// A word the row does not draw as text gives no piece that holds it: a reply's fallback (HTML or plain), a pill,
    /// a spoiler, an inline picture's alt, inline and block maths, a closed `details` body, and a word glued to a pill or
    /// a spoiler, whose end is only known once the row draws the pill's name.
    @Test func wordsTheRowDoesNotDrawAsTextAreLeftOut() {
        // Arrange
        let documents = Self.leftOut

        // Act
        let pieces = documents.map(MarkableText.pieces(of:))

        // Assert
        for (index, found) in pieces.enumerated() {
            #expect(!found.contains { $0.contains("deploy") }, "document \(index): \(found)")
            #expect(found.contains { $0.contains("ok") } || index == 7, "document \(index): \(found)")
        }
    }

    /// Documents whose only "deploy" the row does not draw as text; the closed `details` one (index 7) has no "ok".
    static let leftOut: [RichDocument] = {
        let pill = #"<a href="https://matrix.to/#/@bob:example.org">Bob</a>"#
        return [
            RichContent.document(html: "<mx-reply><blockquote>the deploy</blockquote></mx-reply>ok"),
            RichContent.document(body: UserText("> <@bob:example.org> the deploy\n\nok"), formatted: nil, reply: .reply),
            RichContent.document(html: #"ok <a href="https://matrix.to/#/@deploy:example.org">deploy</a> ok"#),
            RichContent.document(html: "ok <span data-mx-spoiler>deploy</span> ok"),
            RichContent.document(html: #"ok <img src="mxc://example.org/x" alt="deploy"> ok"#),
            RichContent.document(html: #"ok <span data-mx-maths="deploy">deploy</span> ok"#),
            RichContent.document(html: #"<div data-mx-maths="deploy">deploy</div><p>ok</p>"#),
            RichContent.document(html: "<details><summary>notes</summary><p>deploy</p></details>"),
            RichContent.document(html: "ok \(pill)deploy ok"),
            RichContent.document(html: "ok deploy<span data-mx-spoiler>s</span> ok"),
        ]
    }()

    /// A line of styled text and a link, then a line break.
    static let styledLine = #"the <b>de</b>ploy is <a href="https://example.org">done</a><br>next"#

    /// A paragraph, a code block of two lines, a table with a caption, and a closed `details` block.
    static let blockLines =
        "<p>one</p><pre><code>two\nthree</code></pre><table><caption>four</caption><tr><td>five</td><td>six</td></tr></table>"
        + "<details><summary>seven</summary><p>eight</p></details>"

    /// What the row draws as text stays whole across styles and links, and each line is a piece of its own, as the row
    /// draws it: a line break, a paragraph, a code block's lines, a table's caption and cells, a `details` summary.
    @Test func drawnTextIsKeptWholeALineAtATime() {
        // Arrange
        let styled = RichContent.document(html: Self.styledLine)
        let blocks = RichContent.document(html: Self.blockLines)

        // Act
        let lines = MarkableText.pieces(of: styled)
        let parts = MarkableText.pieces(of: blocks)

        // Assert
        #expect(lines == ["the deploy is done", "next"])
        #expect(parts.map { $0.trimmingCharacters(in: .whitespaces) } == ["one", "two", "three", "four", "five", "six", "seven"])
    }
}
