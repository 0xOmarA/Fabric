import FabricCore

/// A deterministic generator (SplitMix64), so every corpus is the same on every run.
struct SeededGenerator: RandomNumberGenerator {
    /// The state.
    private var state: UInt64

    /// A generator from a seed.
    init(seed: UInt64) {
        state = seed
    }

    /// The next 64 random bits.
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

/// Random message text over a mixed alphabet: ASCII letters in both cases, digits, punctuation and operators,
/// accented Latin, Cyrillic, Han, Kana, Hangul, full-width forms and whitespace runs.
enum MixedText {
    /// The pieces texts are built from; several are multi-scalar on purpose.
    static let pieces: [String] = [
        "a", "b", "c", "x", "Q", "Z", "hello", "World", "café", "SOCIÉTÉ", "naïve", "Ünïcode", "c++", "a:b", "10:30", "NEAR",
        "(", ")", "*", "\"", "-", "OR", "AND", ".", ",", "!", "?", "#tag", "@user:fabric.test", "привет", "МИР", "東京", "部屋",
        "日本語", "ひらがな", "カタカナ", "한국어", "문장", "ＡＢＣ", "１２３", "ﬁle", "x²", "  ", " ", "\n", "\t ",
    ]

    /// A text of `count` pieces separated by single spaces or nothing.
    static func text(pieces count: Int, using generator: inout SeededGenerator) -> String {
        (0..<count).map { _ in
            let piece = pieces.randomElement(using: &generator) ?? "a"
            return Bool.random(using: &generator) ? piece + " " : piece
        }.joined()
    }
}
