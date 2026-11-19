import Foundation
import Testing

@testable import FabricSearch
@testable import FabricSearchEngine

/// Properties of the search analyser over random mixed-script texts and very large inputs: positions never decrease,
/// every token is non-empty and folded, the same text gives the same tokens on any thread, a single letter never
/// matches inside a word (M24), and the work of a megabyte stays linear in its length.
struct AnalyzerPropertyTests {
    private let analyzer = SearchAnalyzer(forms: TableWordForms.standard)

    /// Over 800 random texts: positions never decrease, every token's text is non-empty and folded (the accented
    /// token is the folded word, U+001E, then the spelling case-folded only and differing from its folded form).
    /// Fails if a token is emitted out of order, empty, or unfolded, or an accented token lacks its folded word.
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
                    let halves = token.text.split(
                        separator: Character(SearchAnalyzer.accentSeparator), maxSplits: 1,
                        omittingEmptySubsequences: false)
                    return halves.count == 2 && AnalysisFolding.accented(halves[1]) == String(halves[1])
                        && AnalysisFolding.folded(halves[1]) != String(halves[1])
                        && AnalysisFolding.folded(halves[1]) == String(halves[0])
                case .word, .part, .form, .number, .cjkPair, .cjkCharacter:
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

    /// Hostile text, a megabyte of each shape that could make analysis run away: one character, combining marks on one
    /// letter, zero-width joiners between emoji, one very long word, alternating scripts, emoji sequences, text with no
    /// break opportunity (word joiners between letters), Thai with no spaces, camelCase, joined parts, Korean, Chinese.
    /// For every shape: the work stays within a bound linear in the analysed length (counted in the analyser's own
    /// steps, never by a clock); the system's word splitter, whose own cost grows faster than its input on a long
    /// unbroken stretch, is handed each analysed scalar once, in calls of at most `TextSegments.splitterStretch`
    /// scalars (so at least one call per 4,096 bytes); the tokens stay within `AnalysisLimits`, and the analyser says
    /// it cut the text. Fails on any step that grows faster than the text, on a splitter call past its stretch or a
    /// scalar handed over twice, or on a token or token count past its limit.
    @Test func hostileTextStaysWithinLinearWorkAndTheLimits() {
        // Arrange
        let size = 1 << 20
        let shapes: [(String, String)] = [
            ("one character", String(repeating: "a", count: size)),
            ("combining marks", "a" + String(repeating: "\u{301}", count: size / 2)),
            ("zero-width joiners", String(repeating: "👨\u{200D}", count: size / 7)),
            ("one long word", String((0..<size).map { "abcdefghijklmnopqrstuvwxyz".randomElementFixed($0) })),
            ("alternating scripts", String(repeating: "aあb한c中dи", count: size / 16)),
            ("emoji sequences", String(repeating: "👍🏽", count: size / 8)),
            ("no break opportunity", String(repeating: "a\u{2060}", count: size / 4)),
            ("Thai without spaces", String(repeating: "ภาษาไทยไม่มีช่องว่าง", count: size / 57)),
            ("camelCase", String(repeating: "aB", count: size / 2)),
            ("joined parts", String(repeating: "a.", count: size / 2)),
            ("Korean", String(repeating: "학교에서 ", count: size / 13)),
            ("Chinese", String(repeating: "検", count: size / 3)),
        ]
        let analyzer = SearchAnalyzer(forms: TableWordForms(table: [:]))

        // Act
        let results = shapes.map { name, text in
            var work = AnalysisWork()
            let document = analyzer.analyzed(text, work: &work)
            return (name, min(text.utf8.count, AnalysisLimits.textBytes), work, document)
        }

        // Assert
        for (name, analysedBytes, work, document) in results {
            #expect(work.steps <= 4 * analysedBytes + 1_000, "\(name): \(work.steps) steps for \(analysedBytes) bytes")
            #expect(work.longestSplitterStretch <= TextSegments.splitterStretch, "\(name): \(work.longestSplitterStretch)")
            #expect(work.splitterScalars <= analysedBytes, "\(name): \(work.splitterScalars) scalars handed over")
            #expect(work.splitterCalls >= analysedBytes / (4 * TextSegments.splitterStretch), "\(name): \(work.splitterCalls) calls")
            #expect(document.tokens.count <= AnalysisLimits.tokens, "\(name)")
            #expect(document.tokens.allSatisfy { $0.text.utf8.count <= AnalysisLimits.tokenBytes }, "\(name)")
            #expect(document.tokens.allSatisfy { $0.position < Int32(AnalysisLimits.positions) }, "\(name)")
            #expect(document.cut.contains(.textTooLong), "\(name): \(document.cut)")
        }
    }

    /// Each limit cuts where it says and is reported: 50,000 one-letter words stop at 40,000 positions; a 300-byte word
    /// keeps its first 256 bytes; a word of twelve camelCase parts gives eight; 50,000 words of four tokens each (the word, its accented spelling, two camelCase parts of three letters) stop at
    /// 120,000 tokens; an ordinary message is whole. Fails if a
    /// limit is off by one, not applied, or not reported.
    @Test func eachLimitCutsWhereItSaysAndIsReported() {
        // Arrange
        let analyzer = SearchAnalyzer(forms: TableWordForms(table: [:]))
        let manyWords = String(repeating: "a ", count: 50_000)
        let longWord = String(repeating: "é", count: 150)
        let camel = "oneTwoThreeFourFiveSixSevenEightNineTenElevenTwelve"
        let manyTokens = String(repeating: "abcDÉF ", count: 50_000)
        var work = AnalysisWork()

        // Act
        let words = analyzer.analyzed(manyWords, work: &work)
        let long = analyzer.analyzed(longWord, work: &work)
        let parts = analyzer.analyzed(camel, work: &work)
        let ordinary = analyzer.analyzed("Searching PR-1234 café", work: &work)
        let tokens = analyzer.analyzed(manyTokens, work: &work)

        // Assert
        #expect(words.cut == [.tooManyWords])
        #expect(Set(words.tokens.map(\.position)).count == AnalysisLimits.positions)
        #expect(long.cut == [.tokensShortened])
        #expect(long.tokens.allSatisfy { $0.text.utf8.count <= AnalysisLimits.tokenBytes })
        #expect(long.tokens.contains { $0.mark == .accented && $0.text.hasPrefix(String(repeating: "e", count: 150) + "\u{1E}") })
        #expect(parts.tokens.filter { $0.mark == .part }.count == AnalysisLimits.camelParts)
        #expect(ordinary.cut.isEmpty)
        #expect(tokens.cut.contains(.tooManyTokens))
        #expect(tokens.tokens.count == AnalysisLimits.tokens)
    }

    /// The position limit holds inside a compound too: 39,999 words and then a compound of three parts give exactly
    /// 40,000 positions, the compound's first part the last of them, and the analyser says it stopped. Fails if a
    /// compound's parts run past the limit.
    @Test func positionLimitHoldsInsideACompound() {
        // Arrange
        let analyzer = SearchAnalyzer(forms: TableWordForms(table: [:]))
        let text = String(repeating: "a ", count: AnalysisLimits.positions - 1) + "x-y-z"
        var work = AnalysisWork()

        // Act
        let document = analyzer.analyzed(text, work: &work)

        // Assert
        #expect(Set(document.tokens.map(\.position)).count == AnalysisLimits.positions)
        #expect(document.tokens.last?.text == "x")
        #expect(document.cut == [.tooManyWords])
    }

    /// A splitter that answers with bad numbers costs only those words: reversed ends, ends outside the stretch, a
    /// negative end and ends inside a Unicode scalar are counted in the work and left out, and the good words around
    /// them are still indexed. Fails if a bad word traps (the analysis stops), is indexed, or is not counted.
    @Test func malformedSplitterWordsAreSkippedAndCounted() {
        // Arrange
        let text = "\u{E9}lan word"
        let splitter = FixedSplitter(words: [
            SplitWord(lower: 0, upper: 5), SplitWord(lower: 6, upper: 2), SplitWord(lower: 0, upper: 9_999),
            SplitWord(lower: -3, upper: 2), SplitWord(lower: 1, upper: 5), SplitWord(lower: 6, upper: 10),
        ])
        var work = AnalysisWork()

        // Act
        let segments = TextSegments(text, positionLimit: 100, work: &work, splitter: splitter)
        let words = segments.units.compactMap { unit -> String? in
            guard case .word(_, let range, _) = unit else {
                return nil
            }
            return String(text[range])
        }

        // Assert
        #expect(words == ["\u{E9}lan", "word"])
        #expect(work.rejectedWords == 4)
    }

    /// The system's splitter over 800 random texts and the text that once trapped (`"x \u{301} y"`): no word of it is
    /// rejected, and the words run forward without overlapping. Fails if the splitter's words are not clipped where the
    /// last one ended, or if a well-formed word is rejected.
    @Test func systemSplitterWordsAreWellFormedAndNeverOverlap() {
        // Arrange
        var generator = AnalysisSeededGenerator(seed: 0x5E9)
        let texts = (0..<800).map { _ in AnalysisCorpus.text(using: &generator) } + ["x \u{301} y", "a \u{301}\u{301} b c"]

        // Act
        let failures = texts.filter { text in
            var work = AnalysisWork()
            let segments = TextSegments(text, positionLimit: AnalysisLimits.positions, work: &work)
            var end = text.startIndex
            for case .word(_, let range, _) in segments.units {
                guard range.lowerBound >= end else {
                    return true
                }
                end = range.upperBound
            }
            return work.rejectedWords != 0
        }

        // Assert
        #expect(failures.isEmpty, "\(failures.prefix(3).map(\.debugDescription))")
    }
}

extension String {
    /// A character of `self` picked by `index`, the same every run.
    fileprivate func randomElementFixed(_ index: Int) -> Character {
        let characters = Array(self)
        return characters[Int(UInt(bitPattern: index &* 2_654_435_761) % UInt(characters.count))]
    }
}

/// A splitter that gives the same words for every stretch, as a misbehaving system splitter might.
private struct FixedSplitter: WordSplitting {
    /// The words it gives.
    let words: [SplitWord]

    /// `words`, whatever `part` is.
    func words(in part: String) -> [SplitWord] {
        words
    }
}
