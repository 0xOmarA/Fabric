internal import FabricTestTime

/// Deterministic identifiers and message text shared by the synthetic sync bodies and timelines.
///
/// Everything is drawn from a `SplitMix64`, so a seed fixes every byte. The identifiers are valid under
/// the lenient grammar the parsers apply to received data, and they look like server output (`!hex:server`,
/// `$hex`, `@name:server`) without ever naming a real server.
enum SyntheticContent {
    /// The server name every synthetic identifier carries.
    static let serverName = "synthetic.test"

    /// A room ID such as `!0123456789abcdef:synthetic.test`.
    static func roomId(_ generator: inout SplitMix64) -> String {
        "!\(hex(&generator, digits: 16)):\(serverName)"
    }

    /// An event ID such as `$0123456789abcdef0123456789abcdef`.
    static func eventId(_ generator: inout SplitMix64) -> String {
        "$\(hex(&generator, digits: 32))"
    }

    /// The user ID of the `index`-th synthetic sender.
    static func userId(index: Int) -> String {
        "@sender\(index):\(serverName)"
    }

    /// A message of three to eight words from a fixed vocabulary.
    static func messageBody(_ generator: inout SplitMix64) -> String {
        let count = Int.random(in: 3...8, using: &generator)
        return (0..<count).map { _ in words[Int.random(in: 0..<words.count, using: &generator)] }
            .joined(separator: " ")
    }

    /// `text` as a JSON string literal, escaping what JSON requires.
    static func quoted(_ text: String) -> String {
        let escaped = text.unicodeScalars.map { scalar -> String in
            switch scalar {
            case "\"": "\\\""
            case "\\": "\\\\"
            case "\u{00}"..."\u{1F}": "\\u00" + (scalar.value < 16 ? "0" : "") + String(scalar.value, radix: 16)
            default: String(scalar)
            }
        }
        return "\"" + escaped.joined() + "\""
    }

    /// `digits` lower-case hexadecimal digits.
    private static func hex(_ generator: inout SplitMix64, digits: Int) -> String {
        let text = stride(from: 0, to: digits, by: 16).map { _ in
            let chunk = String(generator.next(), radix: 16)
            return String(repeating: "0", count: 16 - chunk.count) + chunk
        }.joined()
        return String(text.prefix(digits))
    }

    /// The words messages are made of.
    private static let words = [
        "ledger", "harbour", "signal", "paper", "window", "river", "orbit", "copper", "lantern", "field",
        "market", "anchor", "ember", "quiet", "bridge", "garden", "thread", "marble", "compass", "meadow",
        "engine", "velvet", "summit", "pocket", "cinder", "branch", "mirror", "saddle", "ribbon", "harvest",
    ]
}
