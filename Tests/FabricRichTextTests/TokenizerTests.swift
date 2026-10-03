import Testing

@testable import FabricRichText

/// The byte-level tokenizer (ES 1.7.3).
///
/// Weaker oracle (ES 4.2): expected tokens follow the WHATWG tokenizer states for the constructs messages
/// use.
struct TokenizerTests {
    /// Raw-text elements drop their content up to their own end tag only, whatever markup it holds.
    @Test func rawTextContentIsDroppedUpToItsOwnEndTag() {
        // Arrange
        let html = "<script>if (a</b) { x = '</scriptx>'; }</SCRIPT >after<style>p { }</style>"

        // Act
        let tokens = Array(HTMLTokenizer(html))

        // Assert
        #expect(tokens == [
            .startTag(HTMLStartTag(name: "script", attributes: [])), .endTag("script"), .text("after"),
            .startTag(HTMLStartTag(name: "style", attributes: [])), .endTag("style"),
        ])
    }

    /// Quoted, unquoted and valueless attributes are read with references decoded once and names lower-cased;
    /// the first of duplicate names wins.
    @Test func attributesAreReadInEveryForm() {
        // Arrange
        let html = #"<A HREF='x&amp;y' title=a&quot;b data-mx-spoiler class="one" class="two">"#

        // Act
        let tokens = Array(HTMLTokenizer(html))

        // Assert
        #expect(tokens == [
            .startTag(
                HTMLStartTag(
                    name: "a",
                    attributes: [
                        HTMLAttribute(name: "href", value: "x&y"), HTMLAttribute(name: "title", value: "a\"b"),
                        HTMLAttribute(name: "data-mx-spoiler", value: ""), HTMLAttribute(name: "class", value: "one"),
                    ]))
        ])
    }

    /// CRLF and CR become LF, NUL is dropped, and `textarea` keeps its text with references.
    @Test func newlinesNormaliseNulDropsAndTextareaKeepsText() {
        // Arrange
        let html = "a\r\nb\rc\u{0}d<textarea>x &lt;b&gt; <i></textarea>"

        // Act
        let tokens = Array(HTMLTokenizer(html))

        // Assert
        #expect(tokens == [
            .text("a\nb\ncd"), .startTag(HTMLStartTag(name: "textarea", attributes: [])), .text("x <b> <i>"), .endTag("textarea"),
        ])
    }

    /// Legacy references decode without `;` in text but not inside an attribute when followed by `=` or a
    /// letter, as the standard says.
    @Test func legacyReferencesFollowTheAttributeRule() {
        // Arrange
        let html = #"&copy2026 <a href="?a=1&copy=2&ampx">"#

        // Act
        let tokens = Array(HTMLTokenizer(html))

        // Assert
        #expect(tokens == [
            .text("\u{A9}2026 "), .startTag(HTMLStartTag(name: "a", attributes: [HTMLAttribute(name: "href", value: "?a=1&copy=2&ampx")])),
        ])
    }
}
