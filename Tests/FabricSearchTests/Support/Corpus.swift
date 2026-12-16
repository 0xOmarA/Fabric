import FabricSearch
import FabricTestTime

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
    static func text(pieces count: Int, using generator: inout SplitMix64) -> String {
        (0..<count).map { _ in
            let piece = pieces.randomElement(using: &generator) ?? "a"
            return Bool.random(using: &generator) ? piece + " " : piece
        }.joined()
    }
}
