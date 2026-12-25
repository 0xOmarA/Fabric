import Testing

@testable import FabricRichText

/// Link and mention detection in plain text (ES 1.7.4).
///
/// Weaker oracle (ES 4.2): the expected splits are written from the rules of ES 1.7.4 and the spec's
/// identifier grammar; no counterpart detects links.
struct LinkScannerTests {
    /// One scanning case.
    struct Case: Sendable, CustomTestStringConvertible {
        /// What the case shows.
        let rule: String
        let text: String
        /// The dump of the scanned inlines.
        let golden: String

        /// The rule, as the argument label.
        var testDescription: String { rule }
    }

    /// The cases.
    static let cases: [Case] = [
        Case(rule: "an angle bracket label stays out of the URL", text: "<https://example.org|studio>",
             golden: #""<" a<https://example.org>("https://example.org") "|studio>""#),
        Case(rule: "trailing punctuation is trimmed", text: "see https://example.org/a_b.", golden: #""see " a<https://example.org/a_b>("https://example.org/a_b") ".""#),
        Case(
            rule: "balanced parentheses stay, an unbalanced closing one is trimmed",
            text: "(https://en.wikipedia.org/wiki/Foo_(bar))",
            golden: #""(" a<https://en.wikipedia.org/wiki/Foo_(bar)>("https://en.wikipedia.org/wiki/Foo_(bar)") ")""#),
        Case(rule: "www. links read as https", text: "www.example.org/path", golden: #"a<https://www.example.org/path>("www.example.org/path")"#),
        Case(rule: "mailto addresses", text: "mailto:a@example.org,", golden: #"a<mailto:a@example.org>("mailto:a@example.org") ",""#),
        Case(rule: "a bare user ID is a mention", text: "ping @alice:example.org.", golden: #""ping " @<@alice:example.org>("@alice:example.org") ".""#),
        Case(
            rule: "bare aliases and room IDs are mentions",
            text: "#room:example.org and !abc:example.org:8448",
            golden: ##"@<#room:example.org>("#room:example.org") " and " @<!abc:example.org:8448>("!abc:example.org:8448")"##),
        Case(rule: "an e-mail address is not a user ID", text: "write bob@example.org", golden: #""write bob@example.org""#),
        Case(rule: "@room mentions the room", text: "@room please read", golden: #"@<@room>("@room") " please read""#),
        Case(rule: "@roomy is a word", text: "@roomy", golden: #""@roomy""#),
        Case(rule: "a matrix: URI is a mention", text: "matrix:u/alice:example.org", golden: #"@<@alice:example.org>("matrix:u/alice:example.org")"#),
        Case(
            rule: "a matrix: URI keeps the action that applies to its target",
            text: "matrix:u/alice:example.org?action=chat",
            golden: #"@<@alice:example.org!chat>("matrix:u/alice:example.org?action=chat")"#),
        Case(
            rule: "a matrix: URI drops an action that does not apply",
            text: "matrix:u/alice:example.org?action=join",
            golden: #"@<@alice:example.org>("matrix:u/alice:example.org?action=join")"#),
        Case(rule: "a matrix.to permalink is a mention", text: "https://matrix.to/#/@alice:example.org", golden: #"@<@alice:example.org>("https://matrix.to/#/@alice:example.org")"#),
        Case(rule: "an unbalanced quote is trimmed", text: "'https://a.org'", golden: #""'" a<https://a.org>("https://a.org") "'""#),
        Case(rule: "angle brackets end a URL", text: "<https://a.org>", golden: #""<" a<https://a.org>("https://a.org") ">""#),
        Case(rule: "a scheme without a host is text", text: "https:// and http://", golden: #""https:// and http://""#),
        Case(rule: "other schemes are text", text: "javascript:alert(1) ftp://x.org", golden: #""javascript:alert(1) ftp://x.org""#),
        Case(rule: "a match never starts inside an ASCII word", text: "xhttps://a.org", golden: #""xhttps://a.org""#),
        Case(
            rule: "text without spaces in other scripts still links",
            text: "\u{898B}\u{3066}https://a.org",
            golden: "\"\u{898B}\u{3066}\" a<https://a.org>(\"https://a.org\")"),
        Case(rule: "an identifier followed by a letter or a sigil is not matched", text: "!id:e!id:example.org @a:b.c#x", golden: #""!id:e!id:example.org @a:b.c#x""#),
    ]

    /// Every case scans to its golden.
    @Test(arguments: cases) func textScansIntoTextLinksAndMentions(_ entry: Case) {
        let text = entry.text

        let inlines = LinkScanner.inlines(in: text)

        #expect(DocumentDump.inlines(inlines) == entry.golden)
    }

    /// Scanning 100 KB of brackets and dots after a URL finds the one URL and reads each scalar at most three times,
    /// as it does for a tenth of the text: the scanner is linear and has no backtracking (C98), where a rescan from
    /// every bracket would read the text once per bracket.
    @Test(arguments: [3_400, 34_000]) func hundredKilobytesOfPunctuationScanInLinearTime(groups: Int) {
        let text = "https://a.org/" + String(repeating: "(.)", count: groups)

        let outcome = LinkScanner.scan(text)

        #expect(outcome.matches.map(\.range) == [text.startIndex..<text.endIndex])
        #expect(outcome.scalarReads <= 3 * text.unicodeScalars.count)
        #expect(outcome.scalarReads >= text.unicodeScalars.count)
    }
}
