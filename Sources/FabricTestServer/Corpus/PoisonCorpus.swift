/// A seeded corpus of timeline events built to break a renderer (ES 1.7.9, C97): mutated real message shapes, every
/// hard kind of text (emoji sequences, combining marks, right-to-left and bidirectional controls, zero-width characters),
/// HTML from the allowlist and outside it, unclosed and 1,000-deep markup, 40 KB bodies, contents that fail their
/// schema, unknown event types and media with contradictory metadata.
///
/// Event `n` belongs to family `n % 10`; the extremes come at fixed indexes (1,000-deep markup at every index `100k +
/// 2`, a 40,000-character body at every index `500k + 3`), so the first 1,000 events hold every family a hundred times
/// and both extremes, and a prefix of any length is the same events. The same seed always yields the same events, so
/// a failure names an index that reproduces. Every event is one a timeline shows as exactly one row: a message, a media
/// row, or an unsupported row for content that fails its schema or a type Fabric does not know. The presentation row
/// builder reads it (`PoisonCorpusRowTests`).
package enum PoisonCorpus {
    /// The first `count` events, in send order.
    package static func events(count: Int, seed: UInt64 = 0xC97) -> [PoisonEvent] {
        var random = PoisonRandom(seed: seed)
        return (0..<count).map { index in event(index, random: &random) }
    }

    /// Event `index`.
    private static func event(_ index: Int, random: inout PoisonRandom) -> PoisonEvent {
        switch index % 10 {
        case 0:
            return message(#"{"msgtype":"m.text","body":\#(json(words(random: &random, count: 4 + random.below(30))))}"#, .row)
        case 1:
            let html = markup(random: &random, depth: 1 + random.below(6))
            return message(#"{"msgtype":"m.text","body":"html","format":"org.matrix.custom.html","formatted_body":\#(json(html))}"#, .row)
        case 2:
            let depth = index % 100 == 2 ? 1_000 : 50
            let html = String(repeating: "<blockquote><b>", count: depth) + "deep" + String(repeating: "</b></blockquote>", count: depth / 2)
            return message(#"{"msgtype":"m.text","body":"deep","format":"org.matrix.custom.html","formatted_body":\#(json(html))}"#, .row)
        case 3:
            let length = index % 500 == 3 ? 40_000 : 2_000
            let body = String(repeating: "lorem ipsum dolor sit amet ", count: length / 27 + 1).prefix(length) + words(random: &random, count: 4)
            return message(#"{"msgtype":"m.text","body":\#(json(String(body)))}"#, .row)
        case 4:
            return PoisonEvent(type: "m.poll.start", content: #"{"m.poll":\#(random.below(1_000_000)),"m.text":["not","text"]}"#, expectation: .unsupported)
        case 5:
            return PoisonEvent(type: "m.call.invite", content: #"{"call_id":\#(random.below(9)),"version":[],"offer":"sdp"}"#, expectation: .unsupported)
        case 6:
            return PoisonEvent(type: "org.fuzz.kind\(random.below(50))", content: #"{"body":\#(json(words(random: &random, count: 3)))}"#, expectation: .unsupported)
        case 7:
            return message(
                #"{"msgtype":"m.image","body":"picture","url":"mxc://example.org/fuzz\#(index)","info":{"w":"wide","h":-\#(1 + random.below(100)),"size":"huge","mimetype":7,"thumbnail_info":{"w":100000,"h":0}}}"#,
                .row)
        case 8:
            let kind = random.below(2) == 0 ? "m.notice" : "m.emote"
            return message(#"{"msgtype":"\#(kind)","body":\#(json("**" + words(random: &random, count: 5) + "** `code` [link](https://example.org)"))}"#, .row)
        default:
            return message(
                #"{"msgtype":"m.text","body":"> quoted\n\nreply","m.relates_to":{"m.in_reply_to":{"event_id":"$missing\#(random.below(1_000))"}}}"#, .row)
        }
    }

    /// An `m.room.message` with `content`.
    private static func message(_ content: String, _ expectation: PoisonRowExpectation) -> PoisonEvent {
        PoisonEvent(type: "m.room.message", content: content, expectation: expectation)
    }

    /// The pieces of text hard to lay out.
    private static let pieces = [
        "hello", "wörld", "👩‍👩‍👧‍👦", "🇩🇪", "e\u{301}", "مرحبا", "שלום", "日本語", "\u{200B}", "\u{202E}gnirts", "\u{2066}isolate\u{2069}",
        "🏳️‍🌈", "👍🏽", "a\u{0338}\u{0346}\u{0351}", "\u{FEFF}", "Ω≈ç√", "tab\tseparated", "line\nbreak", "<b>not html</b>", "%(message)s", "$5",
    ]

    /// `count` pieces joined by spaces.
    private static func words(random: inout PoisonRandom, count: Int) -> String {
        (0..<count).map { _ in pieces[random.below(pieces.count)] }.joined(separator: " ")
    }

    /// Random markup up to `depth` levels: allowlisted and forbidden tags, attributes, and unclosed elements.
    private static func markup(random: inout PoisonRandom, depth: Int) -> String {
        let tags = ["b", "i", "u", "s", "code", "pre", "blockquote", "ul", "li", "ol", "a href=\"https://example.org\"", "span data-mx-spoiler",
            "font color=\"#ff0000\"", "script", "iframe src=\"x\"", "img src=\"mxc://example.org/e\" alt=\"e\"", "table", "tr", "td", "details", "summary"]
        guard depth > 0 else {
            return words(random: &random, count: 2)
        }
        let tag = tags[random.below(tags.count)]
        let name = String(tag.prefix { $0 != " " })
        let inner = markup(random: &random, depth: depth - 1)
        return random.below(5) == 0 ? "<\(tag)>\(inner)" : "<\(tag)>\(inner)</\(name)>\(words(random: &random, count: 1))"
    }

    /// `text` as a JSON string literal.
    private static func json(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += "\\u" + String(scalar.value, radix: 16).leftPadded(to: 4)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }
}

/// One event of the corpus.
package struct PoisonEvent: Sendable {
    /// The event type.
    package let type: String
    /// The content as JSON text.
    package let content: String
    /// How its row must render.
    package let expectation: PoisonRowExpectation
}

/// How an event's row must render.
package enum PoisonRowExpectation: Sendable, Equatable {
    /// As a message or media row.
    case row
    /// As an unsupported row.
    case unsupported
}

/// SplitMix64, the corpus's deterministic generator.
struct PoisonRandom {
    /// The state.
    private var state: UInt64

    /// A generator seeded with `seed`.
    init(seed: UInt64) {
        state = seed
    }

    /// The next 64 bits.
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }

    /// A number in `0..<bound`.
    mutating func below(_ bound: Int) -> Int {
        Int(next() % UInt64(max(bound, 1)))
    }
}

/// Zero padding for the corpus's `\u` escapes.
extension String {
    /// The string padded with zeros on the left to `length` characters.
    fileprivate func leftPadded(to length: Int) -> String {
        String(repeating: "0", count: max(length - count, 0)) + self
    }
}
