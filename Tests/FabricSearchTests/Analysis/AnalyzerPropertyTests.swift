import Foundation
import Testing

@testable import FabricSearch

/// Properties of the search analyser over random mixed-script texts and very large inputs: positions never decrease,
/// every token is non-empty and folded, the same text gives the same tokens on any thread, a single letter never
/// matches inside a word (M24), and the work of a megabyte stays linear in its length.
struct AnalyzerPropertyTests {
    private let analyzer = SearchAnalyzer(forms: TableWordForms.standard)

    /// Over 800 random texts: positions never decrease, every token's text is non-empty and folded (the accented
    /// spelling case-folded only, and differing from its folded form). Fails if a token is emitted out of order,
    /// empty, or unfolded.
    @Test func positionsNeverDecreaseAndTokensAreFolded() {
        // Arrange
        var generator = AnalysisSeededGenerator(seed: 0xA11A)
        let texts = (0..<800).map { _ in AnalysisCorpus.text(using: &generator) }

        // Act
        let failures = texts.filter { text in
            let tokens = analyzer.document(text)
            let ordered = zip(tokens, tokens.dropFirst()).allSatisfy { $0.position <= $1.position }
            let folded = tokens.allSatisfy { token in
                guard !token.text.isEmpty else {
                    return false
                }
                switch token.mark {
                case .accented:
                    return AnalysisFolding.accented(token.text[...]) == token.text
                        && AnalysisFolding.folded(token.text[...]) != token.text
                case .word, .part, .form, .number, .cjkPair, .cjkCharacter, .field:
                    return AnalysisFolding.folded(token.text[...]) == token.text
                }
            }
            return !ordered || !folded
        }

        // Assert
        #expect(failures.isEmpty, "\(failures.prefix(3).map(\.debugDescription))")
    }

    /// The same text gives the same tokens in the same order, analysed eight times at once on separate tasks, and
    /// twice in a row. Fails if analysis keeps shared state between calls.
    @Test func sameTextGivesSameTokensOnAnyThread() async {
        // Arrange
        var generator = AnalysisSeededGenerator(seed: 0xD371)
        let texts = (0..<40).map { _ in AnalysisCorpus.text(using: &generator) }
        let expected = texts.map { analyzer.document($0) }
        let analyzer = analyzer

        // Act
        let runs = await withTaskGroup(of: [[IndexToken]].self) { group in
            for _ in 0..<8 {
                group.addTask { texts.map { analyzer.document($0) } }
            }
            var all: [[[IndexToken]]] = []
            for await run in group {
                all.append(run)
            }
            return all
        }

        // Assert
        #expect(runs.count == 8)
        #expect(runs.allSatisfy { $0 == expected })
        #expect(texts.map { analyzer.document($0) } == expected)
    }

    /// M24, the owner's second report as a property: over 1,000 random texts, every letter `a` to `z` and every digit
    /// finds a text only where it is a whole word, a whole part or the form of a word. Fails if a letter matches inside
    /// a word.
    @Test func singleCharacterFindsOnlyWholeWordsAndParts() {
        // Arrange
        var generator = AnalysisSeededGenerator(seed: 0x5E77)
        let texts = (0..<1_000).map { _ in AnalysisCorpus.text(using: &generator) }
        let terms = "abcdefghijklmnopqrstuvwxyz0123456789".map { (String($0), analyzer.term(String($0), beginning: true)) }

        // Act
        var failures: [String] = []
        for text in texts {
            let tokens = analyzer.document(text)
            let whole = Set(tokens.filter { [.word, .part, .form, .number].contains($0.mark) }.map(\.text))
            for (character, term) in terms {
                let found = TermMatch.grade(term, in: tokens) != nil
                if found, !whole.contains(character) {
                    failures.append("\(character) in \(text.debugDescription)")
                }
            }
        }

        // Assert
        #expect(failures.isEmpty, "\(failures.prefix(5))")
    }

    /// The work of one megabyte stays within a bound linear in its length, for the shapes that could blow up: one huge
    /// word, a megabyte of joined parts, of camelCase, of Korean, of Chinese, of emoji and of ordinary words. Counted
    /// in the analyser's own steps (characters and units visited, tokens made), never by a clock. The word forms are an
    /// empty table here: the forms' own pass is the system's, and this test bounds the analyser's. Fails on any
    /// quadratic step.
    @Test func aMegabyteFinishesWithinLinearWork() {
        // Arrange
        let size = 1 << 20
        let shapes: [(String, String)] = [
            ("one word", String(repeating: "a", count: size)),
            ("joined parts", String(repeating: "a.", count: size / 2)),
            ("camelCase", String(repeating: "aB", count: size / 2)),
            ("Korean", String(repeating: "학교에서 ", count: size / 5)),
            ("Chinese", String(repeating: "検", count: size)),
            ("emoji", String(repeating: "👍🏽 ", count: size / 3)),
            ("words", String(repeating: "Searching PR-1234 café ", count: size / 23)),
        ]

        let analyzer = SearchAnalyzer(forms: TableWordForms(table: [:]))

        // Act
        let results = shapes.map { name, text in
            var work = AnalysisWork()
            _ = analyzer.document(text, work: &work)
            return (name, text.count, work.steps)
        }

        // Assert
        for (name, length, steps) in results {
            #expect(steps <= 16 * length + 1_000, "\(name): \(steps) steps for \(length) characters")
            #expect(steps >= length / 2, "\(name): the text is visited")
        }
    }
}
