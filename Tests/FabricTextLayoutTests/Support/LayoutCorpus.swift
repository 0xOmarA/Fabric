/// The seeded fuzz corpus of ES 1.7.9 for layout: mutated real shapes, broken UTF-8 and lone surrogates, 1,000-deep
/// HTML, 64 KiB bodies, emoji and combining sequences, and mixed-direction text.
enum LayoutCorpus {
    /// `count` HTML inputs from `seed`.
    static func inputs(seed: UInt64, count: Int) -> [String] {
        var random = SeededGenerator(seed: seed)
        return (0..<count).map { index in
            switch index % 500 {
            case 0: body64KiB(&random)
            case 1...15: deeplyNested(&random)
            case 16...65: brokenEncoding(&random)
            case 66...140: clusters(&random)
            default: mutated(&random)
            }
        }
    }

    /// Fragments mutations insert.
    static let fragments = [
        "<b>", "</b>", "<p>", "</p>", "<li>", "<ul>", "</ul>", "<ol start=-3>", "<td>", "<tr>", "<table>", "</table>",
        "<a href=\"https://x.org\">", "</a>", "<a href=\"https://matrix.to/#/@u:x.org\">", "&amp;", "&#x1F600;", "<br>",
        "<img src=mxc://x.org/y width=5000 height=1>", "<img src=mxc://x.org/z>", "<span data-mx-spoiler>", "</span>",
        "<pre>", "</pre>", "<blockquote>", "</blockquote>", "<details><summary>s</summary>", "</details>", "<hr>",
        "<h1>", "<sup><sup><sup>", "<sub>", "<code>", "<del>", "<font data-mx-bg-color=#123456>", "\n", "\r\n", "\r", "\t",
        "\u{0}", "\u{FEFF}", "\u{202E}", "\u{2066}", "\u{200F}", "\u{2028}", "\u{2029}", "\u{0301}", "\u{200D}",
        "\u{FE0F}", "\u{1F3FB}", "\u{1F1E6}", "שלום", "مرحبا", "日本", " ", "@u:x.org",
    ]

    /// A shape with one to eight random edits.
    private static func mutated(_ random: inout SeededGenerator) -> String {
        var characters = Array(random.pick(LayoutFixtures.varied))
        for _ in 0..<Int.random(in: 1...8, using: &random) {
            let position = characters.isEmpty ? 0 : Int.random(in: 0...characters.count, using: &random)
            switch Int.random(in: 0...2, using: &random) {
            case 0:
                characters.insert(contentsOf: random.pick(fragments), at: position)
            case 1 where !characters.isEmpty:
                let end = min(characters.count, position + Int.random(in: 1...12, using: &random))
                characters.removeSubrange(min(position, end)..<end)
            default:
                characters.insert(contentsOf: random.pick(LayoutFixtures.varied), at: position)
            }
        }
        return String(characters)
    }

    /// 1,000 nested random elements, sometimes left unclosed.
    private static func deeplyNested(_ random: inout SeededGenerator) -> String {
        let tags = ["b", "i", "blockquote", "li", "ul", "ol", "td", "details", "sup", "sub", "code", "pre"]
        let opened = (0..<1_000).map { _ in random.pick(tags) }
        let close = random.chance(1, in: 2) ? opened.reversed().map { "</\($0)>" }.joined() : ""
        return opened.map { "<\($0)>" }.joined() + "deep text שלום \u{1F600}" + close
    }

    /// A body of about 64 KiB of shapes and fragments, the largest event the spec allows.
    private static func body64KiB(_ random: inout SeededGenerator) -> String {
        var body = ""
        while body.utf8.count < 65_536 {
            body += random.chance(1, in: 2) ? random.pick(LayoutFixtures.varied) : random.pick(fragments) + "word "
        }
        return body
    }

    /// Markup around broken UTF-8 (CESU-8 surrogate halves, truncated sequences, controls) decoded the lossy way
    /// the transport decodes it.
    private static func brokenEncoding(_ random: inout SeededGenerator) -> String {
        let broken: [[UInt8]] = [[0xED, 0xA0, 0x80], [0xED, 0xBF, 0xBF], [0xF0, 0x9F], [0xC3], [0xFF, 0xFE], [0x01, 0x1B, 0x7F]]
        var bytes = Array(random.pick(LayoutFixtures.varied).utf8)
        for _ in 0..<Int.random(in: 1...6, using: &random) {
            bytes.insert(contentsOf: random.pick(broken), at: Int.random(in: 0...bytes.count, using: &random))
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Runs of hard clusters (ZWJ families, flags, skin tones, keycaps, tag sequences, stacked combining marks,
    /// Indic conjuncts, broken joins, CR LF) inside and outside markup.
    private static func clusters(_ random: inout SeededGenerator) -> String {
        let pieces = [
            "\u{1F600}", "\u{2764}\u{FE0F}", "\u{1F44D}\u{1F3FD}", "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}",
            "1\u{FE0F}\u{20E3}", "\u{1F1E9}\u{1F1EA}", "\u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}",
            "\u{200D}", "\u{1F3FB}", "\u{FE0F}", "\u{1F1E6}", "e\u{301}\u{302}\u{303}", "\u{0915}\u{094D}\u{0937}",
            "\u{1100}\u{1161}\u{11A8}", "\r\n", "a", " ", "ש\u{05B8}", "\u{0E01}\u{0E33}",
        ]
        let content = (0..<Int.random(in: 1...40, using: &random)).map { _ in random.pick(pieces) }.joined()
        return random.chance(1, in: 2) ? content : "<b>\(content)</b> <a href=\"https://x.org\">\(content)</a> <span data-mx-spoiler>\(content)</span>"
    }
}
