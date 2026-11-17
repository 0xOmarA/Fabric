internal import Foundation

/// The bounds that keep the analyser's work and memory linear in a message's length and bounded whatever it holds
/// (message text is hostile input). A Matrix event is at most 64 KiB, so no real event reaches the text or position
/// limits; they bound what a hostile or broken source could hand the analyser. Past a limit the analyser stops and says
/// so (`AnalyzedDocument.cut`).
enum AnalysisLimits {
    /// The most UTF-8 bytes of a message's text the system's splitter and tagger are given: four times a Matrix event.
    static let textBytes = 262_144
    /// The most positions (words, and Chinese or Japanese characters) of one message.
    static let positions = 40_000
    /// The most tokens of one message: with `tokenBytes`, at most about 40 MB of token text per message.
    static let tokens = 120_000
    /// The most UTF-8 bytes of one token; a longer one keeps its beginning, cut at a scalar.
    static let tokenBytes = 256
    /// The most camelCase parts of one word; the last part keeps the rest of the word.
    static let camelParts = 8

    /// The longest beginning of `text` of at most `utf8Bytes` bytes, cut at a Unicode scalar, never inside one.
    static func prefix(of text: String, utf8Bytes: Int) -> String {
        guard text.utf8.count > utf8Bytes else {
            return text
        }
        let utf8 = text.utf8
        var end = utf8.index(utf8.startIndex, offsetBy: utf8Bytes)
        while end > utf8.startIndex, end.samePosition(in: text.unicodeScalars) == nil {
            end = utf8.index(before: end)
        }
        return String(text[..<end])
    }
}

/// Why the analyser stopped before the end of a message, or shortened what it made.
package enum DocumentCut: Sendable, Hashable, CaseIterable {
    /// The text is longer than `AnalysisLimits.textBytes`; only its beginning was analysed.
    case textTooLong
    /// The text holds more than `AnalysisLimits.positions` words; the rest was left out.
    case tooManyWords
    /// The words gave more than `AnalysisLimits.tokens` tokens; the rest was left out.
    case tooManyTokens
    /// A word longer than `AnalysisLimits.tokenBytes` was kept by its beginning only.
    case tokensShortened
}

/// A message's tokens and where the analyser cut it. A message with any cut is searchable only in the part that was
/// analysed; the writer keeps the cut with the record so coverage can say so.
package struct AnalyzedDocument: Sendable, Hashable {
    /// The tokens, positions dense from 0.
    package let tokens: [IndexToken]
    /// Where the analysis stopped or shortened; empty for a whole message.
    package let cut: Set<DocumentCut>

    /// A document from its parts.
    package init(tokens: [IndexToken], cut: Set<DocumentCut>) {
        self.tokens = tokens
        self.cut = cut
    }
}
