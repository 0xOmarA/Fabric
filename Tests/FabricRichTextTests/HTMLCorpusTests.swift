import FabricCore
import FabricProtocol
import Testing

@testable import FabricRichText

/// The HTML corpus of C61: every allowlisted element and attribute of the spec (`instant_messaging.md`), the
/// elements and attributes it refuses, character references, whitespace and malformed markup.
///
/// Weaker oracle (ES 4.2): nio and tuwunel do not render HTML, so the goldens are derived by hand from the
/// spec's allowlist and the WHATWG parsing rules, never from Fabric's own output.
struct HTMLCorpusTests {
    /// One corpus entry: the rule it exercises, the HTML and the golden dump of its document.
    struct Case: Sendable, CustomTestStringConvertible {
        /// The rule the entry exercises.
        let rule: String
        /// The formatted body.
        let html: String
        /// The expected `DocumentDump` of the document.
        let golden: String

        /// The rule, as the test's argument label.
        var testDescription: String { rule }
    }

    /// The corpus.
    static let corpus: [Case] = [
        Case(rule: "text is a paragraph", html: "plain text", golden: #"p("plain text")"#),
        Case(rule: "b and strong are bold", html: "<b>bold</b> and <strong>strong</strong>", golden: #"p(b("bold") " and " b("strong"))"#),
        Case(
            rule: "the inline styles of the allowlist",
            html: "<i>i</i><em>em</em><u>u</u><s>s</s><del>del</del><sup>sup</sup><sub>sub</sub><code>code</code>",
            golden: #"p(i("i") i("em") u("u") s("s") s("del") sup("sup") sub("sub") c("code"))"#),
        Case(rule: "script content is dropped", html: "<script>alert(1)</script>safe", golden: #"p("safe")"#),
        Case(rule: "style content is dropped", html: "<style>p{color:red}</style><p>styled</p>", golden: #"p("styled")"#),
        Case(rule: "event handler and style attributes are dropped", html: #"<p onclick="evil()" style="font-size:99em">text</p>"#, golden: #"p("text")"#),
        Case(rule: "javascript links keep only their text", html: #"<a href="javascript:alert(1)">click</a>"#, golden: #"p("click")"#),
        Case(rule: "https links keep href and drop target", html: #"<a href="https://example.org/" target="_blank">site</a>"#, golden: #"p(a<https://example.org/>("site"))"#),
        Case(
            rule: "mailto, magnet and ftp are allowlisted schemes",
            html: #"<a href="mailto:a@example.org">mail</a> <a href="magnet:?xt=urn:btih:abc">mag</a> <a href="ftp://ftp.example.org/f">file</a>"#,
            golden: #"p(a<mailto:a@example.org>("mail") " " a<magnet:?xt=urn:btih:abc>("mag") " " a<ftp://ftp.example.org/f>("file"))"#),
        Case(rule: "relative links keep only their text", html: #"<a href="/relative">rel</a>"#, golden: #"p("rel")"#),
        Case(rule: "data links keep only their text", html: #"<a href="data:text/html,x">data</a>"#, golden: #"p("data")"#),
        Case(rule: "an external image keeps only its alt text", html: #"<img src="https://evil.example/track.png" alt="tracker">"#, golden: #"p("tracker")"#),
        Case(rule: "an external image without alt leaves nothing", html: #"<img src="http://evil.example/y.png">"#, golden: ""),
        Case(
            rule: "an mxc image keeps src, alt and size",
            html: #"<img src="mxc://example.org/abc" alt=":emoji:" title="t" width="32" height="32" onerror="x()">"#,
            golden: #"p(img<mxc://example.org/abc|:emoji:|32x32>)"#),
        Case(rule: "an mxc image with one side declares an invalid size", html: #"<img src="mxc://example.org/abc" alt="e" width="32">"#, golden: #"p(img<mxc://example.org/abc|e|invalid>)"#),
        Case(
            rule: "data-mx-emoticon without a value makes a custom emote that keeps its title",
            html: #"<img data-mx-emoticon src="mxc://example.org/cat" alt="a waving cat" title="cat_wave" height="32">"#,
            golden: #"p(emote<mxc://example.org/cat|a waving cat|cat_wave>)"#),
        Case(
            rule: "a custom emote drops the size it declares",
            html: #"<img data-mx-emoticon src="mxc://example.org/cat" alt="cat" width="64" height="48">"#, golden: #"p(emote<mxc://example.org/cat|cat|->)"#),
        Case(
            rule: "an empty data-mx-emoticon value still makes a custom emote",
            html: #"<img data-mx-emoticon="" src="mxc://example.org/cat" alt="cat" height="32">"#, golden: #"p(emote<mxc://example.org/cat|cat|->)"#),
        Case(
            rule: "the value of data-mx-emoticon is ignored",
            html: #"<img data-mx-emoticon="false" src="mxc://example.org/cat" alt="cat" title="" height="32">"#,
            golden: #"p(emote<mxc://example.org/cat|cat|->)"#),
        Case(
            rule: "span colours are #RRGGBB in either case",
            html: ##"<span data-mx-color="#FF0000" data-mx-bg-color="#00ff00">c</span>"##,
            golden: #"p(color<#ff0000/#00ff00>("c"))"#),
        Case(rule: "a colour name is refused", html: #"<span data-mx-color="red">c</span>"#, golden: #"p("c")"#),
        Case(rule: "deprecated font maps to span with its color", html: ##"<font color="#0000ff">f</font>"##, golden: #"p(color<#0000ff/->("f"))"#),
        Case(rule: "font takes data-mx-color too", html: ##"<font data-mx-color="#0000FF">f</font>"##, golden: #"p(color<#0000ff/->("f"))"#),
        Case(rule: "a spoiler without a reason", html: "Alice <span data-mx-spoiler>lived happily</span> in the movie.", golden: #"p("Alice " spoiler("lived happily") " in the movie.")"#),
        Case(rule: "a spoiler with a reason", html: "<span data-mx-spoiler='health of alice'>x</span>", golden: #"p(spoiler<health of alice>("x"))"#),
        Case(
            rule: "inline maths keeps its source and fallback",
            html: "This is an equation:\n      <span data-mx-maths=\"\\sin(x)=\\frac{a}{b}\">\n        sin(<i>x</i>)=<sup><i>a</i></sup>/<sub><i>b</i></sub>\n      </span>",
            golden: #"p("This is an equation: " math"\\sin(x)=\\frac{a}{b}"("sin(" i("x") ")=" sup(i("a")) "/" sub(i("b"))))"#),
        Case(rule: "block maths keeps its source and fallback", html: #"<div data-mx-maths="x^2">x<sup>2</sup></div>"#, golden: #"maths"x^2"[p("x" sup("2"))]"#),
        Case(rule: "mx-reply is removed with its content", html: "<mx-reply><blockquote>quoted <a href=\"https://matrix.to/#/@a:b.c\">a</a></blockquote></mx-reply>reply", golden: #"p("reply")"#),
        Case(rule: "headings h1 to h6", html: "<h1>One</h1><h6>Six</h6>", golden: #"h1("One") h6("Six")"#),
        Case(rule: "h7 is unknown and unwrapped", html: "<h7>x</h7>", golden: #"p("x")"#),
        Case(rule: "blockquote holds blocks", html: "<blockquote><p>quote</p></blockquote>", golden: #"quote[p("quote")]"#),
        Case(rule: "ul items", html: "<ul><li>a</li><li>b</li></ul>", golden: #"ul[[p("a")] [p("b")]]"#),
        Case(rule: "ol honours start", html: #"<ol start="3"><li>c</li></ol>"#, golden: #"ol3[[p("c")]]"#),
        Case(rule: "an unreadable start starts at one", html: #"<ol start="abc"><li>c</li></ol>"#, golden: #"ol1[[p("c")]]"#),
        Case(rule: "li closes an open li", html: "<ul><li>a<li>b</ul>", golden: #"ul[[p("a")] [p("b")]]"#),
        Case(rule: "a language class names the code block", html: "<pre><code class=\"language-swift\">let x = 1\n</code></pre>", golden: #"code<swift>"let x = 1""#),
        Case(rule: "only valid language- classes count", html: "<pre><code class=\"lang-x language-bad&lt;&gt;\">x</code></pre>", golden: #"code"x""#),
        Case(rule: "pre keeps whitespace and drops its leading newline", html: "<pre>\n  indented\n    more</pre>", golden: #"code"  indented\n    more""#),
        Case(
            rule: "tables with caption, head and body",
            html: "<table><caption>Cap</caption><thead><tr><th>H</th></tr></thead><tbody><tr><td>D</td></tr></tbody></table>",
            golden: #"table{caption("Cap") head[tr[th[p("H")]]] body[tr[td[p("D")]]]}"#),
        Case(rule: "td closes an open td", html: "<table><tr><td>a<td>b</table>", golden: #"table{head[] body[tr[td[p("a")] td[p("b")]]]}"#),
        Case(rule: "details and summary", html: "<details><summary>More</summary><p>Hidden</p></details>", golden: #"details("More")[p("Hidden")]"#),
        Case(rule: "hr separates paragraphs", html: "a<hr>b", golden: #"p("a") hr p("b")"#),
        Case(rule: "br is a hard line break", html: "line one<br>line two", golden: #"p("line one" br "line two")"#),
        Case(rule: "p separates paragraphs without blank lines", html: "<p>para one</p>\n<p>para two</p>", golden: #"p("para one") p("para two")"#),
        Case(rule: "whitespace collapses outside pre", html: "  lots   of\n\twhitespace  ", golden: #"p("lots of whitespace")"#),
        Case(rule: "a lone tab between words stays a tab", html: "words,\ta tab\t", golden: "p(\"words,\ta tab\")"),
        Case(
            rule: "references decode exactly once",
            html: "&amp;amp; &lt;b&gt; &copy; &#169; &#x1F600; &notit; &bogus; caf&eacute;",
            golden: "p(\"&amp; <b> \u{A9} \u{A9} \u{1F600} \u{AC}it; &bogus; caf\u{E9}\")"),
        Case(rule: "invalid numeric references become U+FFFD", html: "&#0; &#xD800; &#x110000; &#128;", golden: "p(\"\u{FFFD} \u{FFFD} \u{FFFD} \u{20AC}\")"),
        Case(rule: "unknown elements are unwrapped", html: "<unknown-tag>kept</unknown-tag> <marquee>also</marquee>", golden: #"p("kept also")"#),
        Case(rule: "template and head are dropped", html: "<template>hidden</template><head><title>t</title></head>shown", golden: #"p("shown")"#),
        Case(rule: "a matrix.to user link is a mention", html: #"<a href="https://matrix.to/#/@alice:example.org">Alice</a>"#, golden: #"p(@<@alice:example.org>("Alice"))"#),
        Case(rule: "an encoded alias link is a room mention", html: #"<a href="https://matrix.to/#/%23room%3Aexample.org">#room</a>"#, golden: ##"p(@<#room:example.org>("#room"))"##),
        Case(
            rule: "an event permalink keeps its via servers",
            html: #"<a href="https://matrix.to/#/!r:example.org/$e?via=example.org&amp;via=other.org">link</a>"#,
            golden: #"p(@<!r:example.org/$e?via=example.org,other.org>("link"))"#),
        Case(rule: "a matrix: URI is a mention", html: #"<a href="matrix:u/bob:example.org">Bob</a>"#, golden: #"p(@<@bob:example.org>("Bob"))"#),
        Case(
            rule: "a matrix: URI mention keeps its applicable action", html: #"<a href="matrix:u/alice:example.org?action=chat">chat with Alice</a>"#,
            golden: #"p(@<@alice:example.org!chat>("chat with Alice"))"#),
        Case(
            rule: "a matrix: URI mention ignores an action of another kind of target",
            html: #"<a href="matrix:roomid/r:example.org?via=example.org&amp;action=chat">room</a>"#, golden: #"p(@<!r:example.org?via=example.org>("room"))"#),
        Case(rule: "a URL-looking text to another host is marked", html: #"<a href="https://evil.example">https://bank.example</a>"#, golden: #"p(a<https://evil.example|differs>("https://bank.example"))"#),
        Case(rule: "bare URLs in text are linked without trailing punctuation", html: "see https://example.org/path.", golden: #"p("see " a<https://example.org/path>("https://example.org/path") ".")"#),
        Case(rule: "URLs in code are not linked", html: "<code>https://not.linked</code>", golden: #"p(c("https://not.linked"))"#),
        Case(rule: "bold around a paragraph is distributed", html: "<b><p>para in bold</p></b>", golden: #"p(b("para in bold"))"#),
        Case(rule: "a block start closes an open p", html: "<p>a<div>b</div>c</p>", golden: #"p("a") p("b") p("c")"#),
        Case(rule: "stray angle brackets are text", html: "<<>>", golden: #"p("<<>>")"#),
        Case(rule: "unclosed elements close at the end", html: "<b>unclosed", golden: #"p(b("unclosed"))"#),
        Case(rule: "comments are dropped, including the abrupt form", html: "<!-- comment -->visible<!-->x", golden: #"p("visiblex")"#),
        Case(rule: "svg is dropped with its content", html: "<svg><text>drawn</text></svg>after", golden: #"p("after")"#),
        Case(rule: "links never nest", html: #"<a href="https://a.org"><a href="https://b.org">b</a></a>"#, golden: #"p(a<https://b.org>("b"))"#),
        Case(rule: "a tag cut off by the end is dropped", html: "text<b class=\"x", golden: #"p("text")"#),
        Case(rule: "attributes without quotes and duplicates keep the first", html: "<a href=https://one.example href=https://two.example>x</a>", golden: #"p(a<https://one.example>("x"))"#),
    ]

    /// Every corpus entry renders to its spec-derived golden (C61, RENDER-07).
    @Test(arguments: corpus) func htmlCorpusRendersPerSpecAllowlist(_ entry: Case) {
        // Arrange
        let html = entry.html

        // Act
        let document = RichContent.document(html: html)

        // Assert
        #expect(DocumentDump.dump(document) == entry.golden)
    }

    /// Elements nested deeper than 100 levels are unwrapped into their text, so the deepest kept element is
    /// the hundredth (spec nesting limit).
    @Test func nestingBeyondOneHundredLevelsIsUnwrappedIntoText() {
        // Arrange
        let html = String(repeating: "<i>", count: 150) + "deep" + String(repeating: "</i>", count: 150) + " after"

        // Act
        let document = RichContent.document(html: html)

        // Assert
        let expectedInner = (0..<100).reduce(#""deep""#) { inner, _ in "i(\(inner))" }
        #expect(DocumentDump.dump(document) == #"p("# + expectedInner + #" " after")"#)
    }

    /// A formatted body that sanitises to nothing falls back to the plain body, so the message never renders
    /// empty.
    @Test func emptySanitisedHtmlFallsBackToBody() {
        // Arrange
        let formatted = FormattedBody(format: .customHTML, body: "<script>x</script>")

        // Act
        let document = RichContent.document(body: UserText("the body"), formatted: formatted, reply: .standalone)

        // Assert
        #expect(DocumentDump.dump(document) == #"p("the body")"#)
    }
}
