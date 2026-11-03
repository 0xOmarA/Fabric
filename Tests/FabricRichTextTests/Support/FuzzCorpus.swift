/// The seeded fuzz corpus of ES 1.7.9: mutated real shapes, lone surrogates and broken UTF-8, 1,000-deep
/// HTML, 64 KiB bodies and emoji sequences.
///
/// Each input is generated from the corpus seed and its own index (`SeededGenerator(seed:item:)`), so a test splits
/// a corpus into shards that run as separate cases: every shard generates exactly its own inputs, and together the
/// shards check every input of the corpus.
enum FuzzCorpus {
    /// The inputs at `indices` of the corpus seeded with `seed`. Every hundred inputs hold one 64 KiB body, three
    /// 1,000-deep nests, ten broken encodings, fifteen emoji runs and seventy-one mutated shapes.
    static func inputs(seed: UInt64, indices: Range<Int>) -> [String] {
        indices.map { index in
            var random = SeededGenerator(seed: seed, item: index)
            return switch index % 100 {
            case 0: body64KiB(&random)
            case 1, 2, 3: deeplyNested(&random)
            case 4...13: brokenEncoding(&random)
            case 14...28: emojiMarkup(&random)
            default: mutatedShape(&random)
            }
        }
    }

    /// The index range of shard `shard` when a corpus of `size` inputs is split into `shards` equal shards.
    static func slice(_ shard: Int, of shards: Int, size: Int) -> Range<Int> {
        let length = size / shards
        return (shard * length)..<(shard == shards - 1 ? size : (shard + 1) * length)
    }

    /// Realistic message shapes beyond the spec corpus.
    static let shapes = [
        "<mx-reply><blockquote><a href=\"https://matrix.to/#/!r:x.org/$e\">In reply to</a> <a href=\"https://matrix.to/#/@a:x.org\">@a:x.org</a><br>original</blockquote></mx-reply>reply text",
        "<p>Hello <strong>world</strong>, see <a href=\"https://example.org\">this</a> and <code>x = 1</code></p>",
        "<ul><li>one</li><li>two<ul><li>nested</li></ul></li></ul><ol start=\"5\"><li>five</li></ol>",
        "<pre><code class=\"language-rust\">fn main() {\n    println!(\"&lt;hi&gt;\");\n}\n</code></pre>",
        "<table><thead><tr><th>a</th><th>b</th></tr></thead><tbody><tr><td>1</td><td>2</td></tr></tbody></table>",
        "<span data-mx-spoiler=\"plot\"><font color=\"#ff00ff\">secret</font></span> <img src=\"mxc://x.org/e\" alt=\":e:\" height=\"20\">",
        "<details><summary>Logs</summary><pre>line 1\nline 2</pre></details><hr><h2>Title</h2>",
        "plain @alice:example.org #room:example.org !id:example.org www.example.org/path_(x) mailto:a@b.c matrix:r/r:x.org",
    ]

    /// Fragments mutations insert.
    static let fragments = [
        "<b>", "</b>", "<p>", "</p>", "<li>", "<ul>", "</ul>", "<td>", "<tr>", "<table>", "</table>", "<a href=\"https://x.org\">",
        "<a href=\"javascript:x\">", "</a>", "&amp;", "&#x1F600;", "&#", "&", "<!--", "-->", "<script>", "</script>", "<", ">", "\"",
        "'", "=", "<br/>", "<img src=mxc://x.org/y>", "<span data-mx-maths=\"x\">", "<div data-mx-maths=\"y\">", "</div>", "</span>",
        "<pre>", "</pre>", "\n", "\r\n", "\t", "\u{0}", "\u{FEFF}", "\u{202E}", "\u{2066}", "https://", "@u:x.org", " ", "<mx-reply>",
        "<summary>", "<details>", "<caption>", "</ol>", "<ol start=-7>", "<font color=#123456>", "<h1>", "<hr>", "<xmp>", "<title>",
        "<a href=\"matrix:u/a:x.org?action=chat\">", "<a href=\"matrix:roomid/r:x.org/e/e?via=x.org&amp;action=join\">", "?action=",
        "&action=join", "&amp;action=chat&amp;action=chat", "?via=&action=JOIN", "%2F", "%",
    ]

    /// A spec or realistic shape with one to eight random edits.
    private static func mutatedShape(_ random: inout SeededGenerator) -> String {
        let bases = HTMLCorpusTests.corpus.map(\.html) + shapes
        var characters = Array(random.pick(bases))
        for _ in 0..<Int.random(in: 1...8, using: &random) {
            let position = characters.isEmpty ? 0 : Int.random(in: 0...characters.count, using: &random)
            switch Int.random(in: 0...3, using: &random) {
            case 0:
                characters.insert(contentsOf: random.pick(fragments), at: position)
            case 1 where !characters.isEmpty:
                let end = min(characters.count, position + Int.random(in: 1...12, using: &random))
                characters.removeSubrange(min(position, end)..<end)
            case 2 where !characters.isEmpty:
                let start = min(position, characters.count - 1)
                let end = min(characters.count, start + Int.random(in: 1...20, using: &random))
                characters.insert(contentsOf: characters[start..<end], at: start)
            default:
                characters.insert(contentsOf: random.pick(bases), at: position)
            }
        }
        return String(characters)
    }

    /// 1,000 nested random elements, sometimes left unclosed.
    private static func deeplyNested(_ random: inout SeededGenerator) -> String {
        let tags = ["b", "i", "span", "blockquote", "div", "li", "ul", "td", "a", "details", "font", "sup"]
        let opened = (0..<1_000).map { _ in random.pick(tags) }
        let open = opened.map { $0 == "a" ? "<a href=\"https://x.org\">" : $0 == "span" ? "<span data-mx-spoiler>" : "<\($0)>" }.joined()
        let close = random.chance(1, in: 2) ? opened.reversed().map { "</\($0)>" }.joined() : ""
        return open + "deep text https://x.org" + close
    }

    /// A body of about 64 KiB built from repeated fragments and shapes.
    private static func body64KiB(_ random: inout SeededGenerator) -> String {
        var body = ""
        while body.utf8.count < 65_536 {
            body += random.chance(1, in: 2) ? random.pick(shapes) : random.pick(fragments) + "word "
        }
        return body
    }

    /// Markup around broken UTF-8: CESU-8 surrogate halves (lone surrogates as bytes), truncated sequences and
    /// controls, decoded the lossy way the transport decodes them.
    private static func brokenEncoding(_ random: inout SeededGenerator) -> String {
        let broken: [[UInt8]] = [[0xED, 0xA0, 0x80], [0xED, 0xBF, 0xBF], [0xF0, 0x9F], [0xC3], [0xFF, 0xFE], [0x01, 0x1B, 0x7F]]
        var bytes = Array(random.pick(shapes).utf8)
        for _ in 0..<Int.random(in: 1...6, using: &random) {
            bytes.insert(contentsOf: random.pick(broken), at: Int.random(in: 0...bytes.count, using: &random))
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Emoji sequences (presentation, VS16, skin tones, ZWJ families, keycaps, flags, tag sequences, broken
    /// joins) inside and outside markup.
    private static func emojiMarkup(_ random: inout SeededGenerator) -> String {
        let pieces = [
            "\u{1F600}", "\u{2764}\u{FE0F}", "\u{1F44D}\u{1F3FD}", "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}",
            "1\u{FE0F}\u{20E3}", "\u{1F1E9}\u{1F1EA}", "\u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}",
            "\u{200D}", "\u{1F3FB}", "\u{FE0F}", "\u{1F1E6}", "e\u{301}", "\u{0915}\u{094D}\u{0937}",
        ]
        let content = (0..<Int.random(in: 1...14, using: &random)).map { _ in random.pick(pieces) }.joined()
        return random.chance(1, in: 2) ? content : "<b>\(content)</b> <span data-mx-spoiler>\(content)</span>"
    }
}
