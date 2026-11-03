import FabricPush
import Testing

/// The iterative glob matcher (PN 1.6.2 "Globs").
struct GlobMatcherTests {
    /// For every pattern over `a`, `b`, `*`, `?` up to length 5 and every value over `a`, `b` up to length 6,
    /// whole-value matching agrees with Swift's regex engine on the translated pattern (weaker oracle: an
    /// independent engine, not a Matrix implementation).
    @Test func wholeValueMatchingAgreesWithARegexTranslation() throws {
        // Arrange
        let patterns = GlobCorpus.strings(over: ["a", "b", "*", "?"], upTo: 5)
        let values = GlobCorpus.strings(over: ["a", "b"], upTo: 6)

        // Act
        let disagreements = try patterns.flatMap { pattern in
            let regex = try Regex(GlobCorpus.wholeRegex(pattern))
            let glob = GlobPattern(pattern)
            return values.filter { value in glob.matches(value, mode: .wholeValue) != (value.wholeMatch(of: regex) != nil) }.map { value in "\(pattern) \(value)" }
        }

        // Assert
        #expect(patterns.count == 1_365)
        #expect(disagreements.isEmpty, "\(disagreements.prefix(5))")
    }

    /// The word-bounded corpus's patterns: every non-empty string over `a`, `*`, `?` and `-` up to length 3.
    static let wordPatterns = GlobCorpus.strings(over: ["a", "*", "?", "-"], upTo: 3).filter { !$0.isEmpty }

    /// The word-bounded corpus holds all 84 patterns, so the per-pattern cases below cover every one.
    @Test func wordBoundedCorpusHoldsEightyFourPatterns() {
        // Arrange
        let alphabet = ["a", "*", "?", "-"]

        // Act
        let patterns = Self.wordPatterns

        // Assert
        #expect(patterns.count == 84)
        #expect(Set(patterns).count == 84)
        #expect(patterns.allSatisfy { pattern in (1...3).contains(pattern.count) && pattern.allSatisfy { alphabet.contains(String($0)) } })
    }

    /// Word-bounded matching agrees with ruma's construction, a regex `(^|\W|\b)pattern(\b|\W|$)` with ASCII
    /// word characters, for each pattern over `a`, `*`, `?`, `-` (one case per pattern) and every value over `a`,
    /// `_`, `-` and space up to length 5.
    @Test(arguments: GlobMatcherTests.wordPatterns) func wordBoundedMatchingAgreesWithRumasConstruction(pattern: String) throws {
        // Arrange
        let values = GlobCorpus.strings(over: ["a", "_", "-", " "], upTo: 5)
        let regex = try Regex(GlobCorpus.wordRegex(pattern)).wordBoundaryKind(.simple).asciiOnlyWordCharacters()
        let glob = GlobPattern(pattern)

        // Act
        let disagreements = values.filter { value in glob.matches(value, mode: .wordBounded) != (value.firstMatch(of: regex) != nil) }
            .map { value in "\(pattern) [\(value)]" }

        // Assert
        #expect(values.count == 1_365)
        #expect(disagreements.isEmpty, "\(disagreements.prefix(5))")
    }

    /// Patterns of 64 tokens and more, which need more than one machine word of positions, match as the glob
    /// rules say, across the word seams (the regex oracle of the short corpus backtracks without end on
    /// these patterns, so the expected outcomes are written out).
    @Test func patternsBeyondOneWordMatchAcrossWordSeams() {
        // Arrange
        let patterns = [
            String(repeating: "ab*", count: 30), String(repeating: "?", count: 63) + "b", String(repeating: "a", count: 64) + "*",
            "*" + String(repeating: "ba", count: 40),
        ]
        let values = [
            String(repeating: "ab", count: 30), String(repeating: "abx", count: 30), String(repeating: "a", count: 63) + "b",
            String(repeating: "a", count: 64) + "b", String(repeating: "a", count: 64), String(repeating: "a", count: 63),
            "x" + String(repeating: "ba", count: 40), String(repeating: "ba", count: 39),
        ]

        // Act
        let matches = patterns.map { pattern in
            values.map { GlobPattern(pattern).matches($0, mode: .wholeValue) }
        }

        // Assert
        #expect(matches[0] == [true, true, false, false, false, false, false, false])
        #expect(matches[1] == [false, false, true, false, false, false, false, false])
        #expect(matches[2] == [false, false, false, true, true, false, false, false])
        #expect(matches[3] == [false, false, false, false, false, false, true, false])
    }

    /// Case-insensitivity uses `lowercased()` on both sides: Greek capitals match their lowercase,
    /// and `?` consumes one `Character`, a whole grapheme cluster.
    @Test func caseFoldingAndCharactersFollowSwiftLowercasing() {
        // Arrange
        let cases: [(pattern: String, value: String)] = [("ΣΟΦΙΑ", "σοφια"), ("caf?", "cafe\u{301}"), ("caf?", "cafe\u{301}x"), ("A?C", "abc")]

        // Act
        let results = cases.map { GlobPattern($0.pattern).matches($0.value, mode: .wholeValue) }

        // Assert
        #expect(results == [true, true, false, true])
    }
}

/// Exhaustive small corpora and the regex translations used as oracles.
private enum GlobCorpus {
    /// Every string over `alphabet` of length 0 to `length`.
    static func strings(over alphabet: [String], upTo length: Int) -> [String] {
        (0..<length).reduce(into: [[""]]) { levels, _ in
            levels.append((levels.last ?? []).flatMap { prefix in alphabet.map { prefix + $0 } })
        }.flatMap { $0 }
    }

    /// The regex body of a glob: `*` is `.*`, `?` is `.`, everything else literal.
    static func body(_ pattern: String) -> String {
        pattern.map { character in
            switch character {
            case "*": "(?s:.*)"
            case "?": "(?s:.)"
            case "-": "\\-"
            default: String(character)
            }
        }.joined()
    }

    /// A whole-value regex.
    static func wholeRegex(_ pattern: String) -> String {
        "(?i)" + body(pattern)
    }

    /// ruma's word-bounded regex.
    static func wordRegex(_ pattern: String) -> String {
        "(?i)(?:^|\\W|\\b)" + body(pattern) + "(?:\\b|\\W|$)"
    }
}
