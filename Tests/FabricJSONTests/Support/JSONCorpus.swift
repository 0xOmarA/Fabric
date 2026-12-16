import FabricJSON
import FabricTestTime

/// Random JSON values and deliberately non-canonical texts of them, from a seeded generator.
///
/// Values hold only what canonical JSON allows (integers within ±(2^53 − 1), no duplicate keys), so the
/// Python counterpart's `canonical_json` is defined on them. Texts vary whitespace, escape characters that
/// need no escape (`\/`, `é`, surrogate pairs for astral characters) and write `-0`, so a passing
/// comparison shows Fabric normalises everything the specification lets vary.
struct JSONCorpus {
    /// The random source.
    private var generator: SplitMix64

    /// A corpus from a seed.
    init(seed: UInt64) {
        generator = SplitMix64(seed: seed)
    }

    /// The corpus of item `index` of the corpus seeded with `seed`, so a shard generates exactly its own items.
    init(seed: UInt64, item index: Int) {
        generator = SplitMix64(seed: seed, item: index)
    }

    /// A random top-level object.
    mutating func object(maxDepth: Int) -> JSONValue {
        .object(randomObject(depth: 0, maxDepth: maxDepth))
    }

    /// A non-canonical text of `value`.
    mutating func text(of value: JSONValue) -> [UInt8] {
        var output: [UInt8] = []
        write(value, into: &output)
        return output
    }

    /// A random integer in `range`.
    mutating func integer(in range: ClosedRange<Int>) -> Int {
        Int.random(in: range, using: &generator)
    }

    /// A random string from the scalar pools.
    mutating func string(maxLength: Int) -> String {
        let length = Int.random(in: 0...maxLength, using: &generator)
        var scalars = String.UnicodeScalarView()
        for _ in 0..<length {
            let pool = Self.pools[Int.random(in: 0..<Self.pools.count, using: &generator)]
            scalars.append(pool[Int.random(in: 0..<pool.count, using: &generator)])
        }
        return String(scalars)
    }

    /// One random value.
    private mutating func value(depth: Int, maxDepth: Int) -> JSONValue {
        let choice = Int.random(in: 0..<(depth < maxDepth ? 8 : 6), using: &generator)
        switch choice {
        case 0: return .null
        case 1: return .bool(Bool.random(using: &generator))
        case 2, 3: return .number(JSONNumber(randomInteger()))
        case 4, 5: return .string(string(maxLength: 12))
        case 6:
            let count = Int.random(in: 0...5, using: &generator)
            return .array((0..<count).map { _ in value(depth: depth + 1, maxDepth: maxDepth) })
        default:
            return .object(randomObject(depth: depth + 1, maxDepth: maxDepth))
        }
    }

    /// A random object with byte-distinct keys.
    private mutating func randomObject(depth: Int, maxDepth: Int) -> JSONObject {
        let count = Int.random(in: 0...6, using: &generator)
        var object = JSONObject()
        for _ in 0..<count {
            let key = JSONKey(string(maxLength: 8))
            guard object[key] == nil else {
                continue
            }
            object[key] = value(depth: depth, maxDepth: maxDepth)
        }
        return object
    }

    /// An integer within ±(2^53 − 1), mostly small.
    private mutating func randomInteger() -> Int64 {
        let limit: Int64 = (1 << 53) - 1
        switch Int.random(in: 0..<4, using: &generator) {
        case 0: return Int64.random(in: -9...9, using: &generator)
        case 1: return Int64.random(in: -100_000...100_000, using: &generator)
        case 2: return Int64.random(in: -limit...limit, using: &generator)
        default: return Bool.random(using: &generator) ? limit : -limit
        }
    }

    /// Writes a value with random whitespace and escapes.
    private mutating func write(_ value: JSONValue, into output: inout [UInt8]) {
        whitespace(into: &output)
        switch value {
        case .null:
            output.append(contentsOf: "null".utf8)
        case .bool(let flag):
            output.append(contentsOf: (flag ? "true" : "false").utf8)
        case .number(let number):
            let zero = number.text == "0" && Int.random(in: 0..<3, using: &generator) == 0
            output.append(contentsOf: (zero ? "-0" : number.text).utf8)
        case .string(let text):
            writeString(text, into: &output)
        case .array(let values):
            output.append(UInt8(ascii: "["))
            for (offset, element) in values.enumerated() {
                if offset > 0 {
                    output.append(UInt8(ascii: ","))
                }
                write(element, into: &output)
            }
            whitespace(into: &output)
            output.append(UInt8(ascii: "]"))
        case .object(let object):
            output.append(UInt8(ascii: "{"))
            for (offset, member) in object.members.enumerated() {
                if offset > 0 {
                    output.append(UInt8(ascii: ","))
                }
                whitespace(into: &output)
                writeString(member.key.rawValue, into: &output)
                whitespace(into: &output)
                output.append(UInt8(ascii: ":"))
                write(member.value, into: &output)
            }
            whitespace(into: &output)
            output.append(UInt8(ascii: "}"))
        }
        whitespace(into: &output)
    }

    /// Writes a string, escaping what must be escaped and, at random, much that need not be.
    private mutating func writeString(_ text: String, into output: inout [UInt8]) {
        output.append(UInt8(ascii: "\""))
        for scalar in text.unicodeScalars {
            let escapeAnyway = Int.random(in: 0..<5, using: &generator) == 0
            switch scalar.value {
            case 0x22: output.append(contentsOf: "\\\"".utf8)
            case 0x5C: output.append(contentsOf: "\\\\".utf8)
            case 0x2F where escapeAnyway: output.append(contentsOf: "\\/".utf8)
            case 0x0A where !escapeAnyway: output.append(contentsOf: "\\n".utf8)
            case 0x09 where !escapeAnyway: output.append(contentsOf: "\\t".utf8)
            case 0x00..<0x20: output.append(contentsOf: Self.unicodeEscape(UInt16(scalar.value)).utf8)
            case 0x10000... where escapeAnyway:
                let offset = scalar.value - 0x10000
                output.append(contentsOf: Self.unicodeEscape(UInt16(0xD800 + (offset >> 10))).utf8)
                output.append(contentsOf: Self.unicodeEscape(UInt16(0xDC00 + (offset & 0x3FF))).utf8)
            case 0x80..<0x10000 where escapeAnyway:
                output.append(contentsOf: Self.unicodeEscape(UInt16(scalar.value)).utf8)
            default:
                output.append(contentsOf: String(scalar).utf8)
            }
        }
        output.append(UInt8(ascii: "\""))
    }

    /// Random insignificant whitespace.
    private mutating func whitespace(into output: inout [UInt8]) {
        let options: [[UInt8]] = [[], [], [0x20], [0x0A], [0x09, 0x20], [0x0D, 0x0A]]
        output.append(contentsOf: options[Int.random(in: 0..<options.count, using: &generator)])
    }

    /// A `\uXXXX` escape with random hex case.
    private static func unicodeEscape(_ unit: UInt16) -> String {
        let hex = String(unit, radix: 16)
        return "\\u" + String(repeating: "0", count: 4 - hex.count) + (unit % 2 == 0 ? hex : hex.uppercased())
    }

    /// Scalar pools: ASCII, control characters, quotes and backslashes, Latin with combining marks, CJK,
    /// RTL scripts, emoji with ZWJ, separators and other specials.
    private static let pools: [[Unicode.Scalar]] = [
        Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 .,:;-_".unicodeScalars),
        (UInt32(0)..<0x20).compactMap { Unicode.Scalar($0) } + [Unicode.Scalar(UInt8(0x7F))],
        Array("\"\\/'{}[]".unicodeScalars),
        Array("éèüçñßøå\u{0301}\u{0308}\u{0327}".unicodeScalars),
        Array("日本語部屋は中文한국어".unicodeScalars),
        Array("مرحباשלוםسلام\u{200F}\u{200E}\u{202E}".unicodeScalars),
        Array("😀🎉👨\u{200D}👩\u{200D}👧🏳\u{FE0F}\u{200D}🌈".unicodeScalars),
        [UInt32(0x2028), 0x2029, 0xFEFF, 0xFFFD, 0x10FFFF, 0xE000, 0x00A0].compactMap { Unicode.Scalar($0) },
    ]
}
