import FabricCore
import FabricTestScratchTesting
import FabricTestSearchQuality
import Foundation
import Testing

@testable import FabricSearchEngine

/// Why a one-letter term, or a short name, finds messages the yardstick says do not hold it (M17, M24, S17): for each
/// such term, every document token of the everyday corpus that one of the term's alternatives matches, in a message
/// whose words (the yardstick's reference) hold the term nowhere as a word, counted by the token's mark and the
/// message word it stands at. Printed for the hand-in; it fails only when the corpus gives nothing to look at.
@Suite(.scratchDirectory, .reportRun)
struct ShortTermMatchesReportTests {
    /// The terms looked at: every letter, every digit, and the name whose marks the yardstick faults.
    private static let terms = "abcdefghijklmnopqrstuvwxyz0123456789".map(String.init) + ["Ana"]

    @Test func whatAShortTermMatchesOutsideItsWords() async throws {
        // Arrange
        let corpus = try await SharedCorpus.corpus(.small)
        let analyzer = SearchAnalyzer(forms: SystemWordForms())
        let documents = corpus.messages.filter { !$0.text.isEmpty && $0.availability == .onThisMac }.map { message in
            let text = UserText(message.text)
            return (message.text, analyzer.document(text), analyzer.wordRanges(of: text), Set(ReferenceText.foldedWords(of: message.text)))
        }

        // Act
        var lines: [String] = []
        for typed in Self.terms {
            let term = analyzer.term(UserText(typed), beginning: false)
            let folded = ReferenceText.fold(typed)
            var found: [String: Int] = [:]
            var messages = 0
            for (text, tokens, ranges, words) in documents where !words.contains(where: { ReferenceText.match($0, term: folded) == .whole }) {
                var matched = false
                for token in tokens {
                    for alternative in term.alternatives
                    where alternative.token.mark == token.mark
                        && (alternative.token.stored == token.stored || (alternative.beginning && token.stored.hasPrefix(alternative.token.stored)))
                    {
                        let word = Int(token.position) < ranges.count ? Self.slice(text, ranges[Int(token.position)]) : "?"
                        found["\(token.mark) \"\(token.text)\" at \"\(word)\"", default: 0] += 1
                        matched = true
                    }
                }
                messages += matched ? 1 : 0
            }
            let alternatives = term.alternatives.map { "\($0.token.mark) \"\($0.token.text)\"\($0.beginning ? "*" : "") \($0.grade)" }
            lines.append("SHORT \"\(typed)\": alternatives [\(alternatives.joined(separator: ", "))] parts \(term.parts.count); \(messages) messages outside its words")
            for (key, count) in found.sorted(by: { $0.value > $1.value }).prefix(8) {
                lines.append("SHORT \"\(typed)\":   \(count)x \(key)")
            }
        }

        // Assert
        for line in lines {
            print(line)
        }
        #expect(documents.count > 1_000)
    }

    /// The UTF-16 `range` of `text`.
    private static func slice(_ text: String, _ range: Range<Int>) -> String {
        let units = Array(text.utf16)
        guard range.lowerBound >= 0, range.upperBound <= units.count else {
            return "?"
        }
        return String(decoding: units[range], as: UTF16.self)
    }
}
