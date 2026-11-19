import CoreText
import FabricCore
import FabricRichText
import Foundation

@testable import FabricTextLayout

/// Requests and documents shared by the layout tests.
enum LayoutFixtures {
    /// The request for `html` at `width` points, with the standard sheet and every `details` block collapsed.
    static func request(
        html: String, width: Int = 600, style: StyleSheet = .standard, names: any MentionNameLookup = NoMentionNames(),
        details: DetailsDisclosure = .allCollapsed
    ) throws -> LayoutRequest {
        LayoutRequest(
            document: RichContent.document(html: html), width: try LayoutWidth(points: Double(width)), style: style,
            names: names, details: details)
    }

    /// The request for a plain body at `width` points.
    static func request(plain: String, width: Int = 600) throws -> LayoutRequest {
        LayoutRequest(
            document: RichContent.document(plainBody: plain), width: try LayoutWidth(points: Double(width)), style: .standard,
            names: NoMentionNames(), details: .allCollapsed)
    }

    /// The grapheme-cluster boundaries of `text` as UTF-16 offsets, from the standard library's `String.Index`
    /// view: the oracle the snapping tests compare against.
    static func clusterBoundaries(of text: String) -> Set<Int> {
        Set(text.indices.map { $0.utf16Offset(in: text) } + [text.utf16.count])
    }

    /// The attribute `key` of the glyph run that shows the UTF-16 offset `offset`, read from the typeset lines
    /// (what Core Text draws), or `nil` when no run shows it or the run lacks the attribute.
    static func runAttribute(_ key: CFString, at offset: Int, in prepared: PreparedText) -> Any? {
        prepared.lines.lazy.compactMap { line in
            (CTLineGetGlyphRuns(line.line) as? [CTRun] ?? []).first { run in
                let range = CTRunGetStringRange(run)
                return (line.sourceOffset(at: range.location)..<line.sourceOffset(at: range.location + range.length)).contains(offset)
            }
        }.first.flatMap { (CTRunGetAttributes($0) as NSDictionary)[key] }
    }

    /// A typical message: a pill, styles, links, inline code and a line break, about 250 bytes of HTML (the
    /// shape of ES-B7's typical message).
    static let typicalMessage = """
        Hey <a href="https://matrix.to/#/@alice:example.org">Alice</a>, the <b>build</b> is <i>green</i> again, see \
        <a href="https://ci.example.org/runs/1234">run 1234</a> and <code>make test</code>.<br>Thanks &amp; cheers!
        """

    /// Documents that exercise every block and inline kind, every script direction, the hard grapheme clusters and
    /// formulas typeset inline and as blocks, a matrix and one that falls back (W12.6).
    static let varied: [String] = [
        typicalMessage,
        String(repeating: "Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor. ", count: 8),
        "<p>שלום עולם, this is mixed <b>עברית</b> and English 123.</p><p>مرحبا بالعالم <a href=\"https://example.org\">رابط</a></p>",
        "\u{1F389}\u{1F389}\u{1F389}",
        "<ul><li>one</li><li>two<ul><li>nested item that is long enough to wrap onto a second line at narrow widths</li></ul></li></ul><ol start=\"5\"><li>five</li><li>six</li></ol>",
        "<table><caption>Results</caption><thead><tr><th>name</th><th>value</th><th>note</th></tr></thead><tbody><tr><td>a</td><td>1</td><td>first</td></tr><tr><td>b</td><td>2</td></tr></tbody></table>",
        "<pre><code class=\"language-swift\">func main() {\n    print(\"hello\")\n}\n</code></pre>",
        "<blockquote><blockquote><blockquote>three levels deep</blockquote>two</blockquote>one</blockquote>after",
        "<details><summary>Logs</summary><pre>line 1\nline 2</pre><span data-mx-spoiler>inner</span></details><hr><h2>Title</h2>",
        "<span data-mx-spoiler=\"plot\">the butler</span> <font color=\"#ff00ff\" data-mx-bg-color=\"#00ff00\">loud</font> <del>gone</del> x<sup>2</sup> H<sub>2</sub>O <u>under</u>",
        "custom <img src=\"mxc://example.org/emoji\" alt=\":party:\" width=\"64\" height=\"64\"> emoji and <img src=\"mxc://example.org/wide\" alt=\":wide:\" width=\"300\" height=\"20\">",
        "日本語のテキストは単語の間にスペースがありません。これは折り返しのテストです。",
        "हिन्दी पाठ क्षत्रिय और ภาษาไทยไม่มีช่องว่างระหว่างคำ",
        "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466} family \u{1F1E9}\u{1F1EA} flag \u{1F44D}\u{1F3FD} 1\u{FE0F}\u{20E3} e\u{301}\u{302} \u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}",
        "<span data-mx-maths=\"x^2\">x squared</span> and <div data-mx-maths=\"\\\\int f\">integral</div>",
        #"Euler: <span data-mx-maths="e^{i\pi}+1=0">e<sup>iπ</sup>+1=0</span>, so <span data-mx-maths="x = \frac{-b \pm \sqrt{b^2-4ac}}{2a}">x=…</span> wraps."#,
        #"<div data-mx-maths="\sum_{k=1}^{n} k = \frac{n(n+1)}{2}">sum</div><div data-mx-maths="\begin{pmatrix} a & b \\ c & d \end{pmatrix}">m</div><div data-mx-maths="\unknowncmd{x}"><b>fallback</b></div>"#,
    ]

    /// The widths the varied documents are laid out at: a narrow column, a phone-like one and the ES-B8 width.
    static let widths = [120, 320, 600]

    /// Every varied document at every width.
    static func variedRequests() throws -> [LayoutRequest] {
        try varied.flatMap { html in try widths.map { try request(html: html, width: $0) } }
    }
}

/// A name lookup over a fixed table of user display names, standing in for DC's member store.
struct TableMentionNames: MentionNameLookup {
    /// Display names by user ID text.
    let users: [String: String]

    /// The name of a listed user; anything else is unknown.
    func name(for target: MentionTarget) -> MentionName {
        guard case .user(let user) = target, let name = users[user.rawValue] else {
            return .unknown
        }
        return .known(UserText(name))
    }
}
