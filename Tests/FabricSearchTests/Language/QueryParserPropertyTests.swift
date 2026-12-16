import FabricTestTime
import Foundation
import Testing

@testable import FabricSearch

/// Properties of the search language's parser over generated and hostile texts: it never fails, its work is
/// linear in the text's length, and every word, prefix, phrase and modifier it reports is the typed characters
/// themselves (Q6, Q7).
struct QueryParserPropertyTests {
    /// The pieces random texts are made of, heavy in the language's and FTS5's syntax.
    private static let pieces = [
        "a", "b", "é", "検", "👍", " ", "  ", "\n", "\"", "“", "”", "-", "*", ":", "OR", "or", "AND", "NEAR(", "(", ")",
        "#", "@", "!", "from:", "in:", "before:", "has:", "is:", "type:", "to:", "2026-11-16", "today", "me", "link",
        "x:y", "^", "{", "}",
    ]

    /// The most scalars the parser may visit and copy per scalar of text, plus a constant.
    private static func workBound(_ text: String) -> Int {
        8 * text.unicodeScalars.count + 8
    }

    /// What is wrong with `query` as a reading of its own text, if anything: a span out of order or outside the
    /// text, or a clause whose content is not the typed characters at its span.
    private static func violations(of query: ParsedSearchQuery) -> [String] {
        var problems: [String] = []
        var previousEnd = 0
        let length = query.text.utf16.count
        for (index, clause) in query.indexedClauses {
            let span = clause.span
            guard span.start >= previousEnd, span.end <= length, span.length > 0 else {
                problems.append("span \(index) \(span) out of order or outside")
                continue
            }
            previousEnd = span.end
            let slice = span.slice(of: query.text)
            let minus = clause.excluded ? "-" : ""
            guard !clause.excluded || slice.hasPrefix("-") else {
                problems.append("excluded \(index) without minus: \(slice)")
                continue
            }
            let rest = String(slice.dropFirst(minus.count))
            switch clause.body {
            case .word(let word):
                if word != rest || word.unicodeScalars.contains(where: SearchQueryParsing.isSpace) {
                    problems.append("word \(index) \(word) is not \(rest)")
                }
            case .prefix(let stem):
                let stars = rest.dropFirst(stem.count)
                if !rest.hasPrefix(stem) || stars.isEmpty || stars.contains(where: { $0 != "*" }) {
                    problems.append("prefix \(index) \(stem) is not \(rest)")
                }
            case .phrase(let phrase):
                let hasQuote = phrase.unicodeScalars.contains(where: SearchQueryParsing.isQuote)
                let first = rest.unicodeScalars.first.map(SearchQueryParsing.isQuote) ?? false
                if !first || !rest.contains(phrase) || hasQuote || phrase.isEmpty {
                    problems.append("phrase \(index) \(phrase) is not in \(rest)")
                }
            case .filter(let filter):
                let name = QueryFolding.asciiLowercased(String(rest.prefix(filter.modifier.rawValue.count + 1)))
                if name != filter.modifier.rawValue + ":" {
                    problems.append("filter \(index) \(filter.modifier) is not \(rest)")
                }
            }
        }
        return problems
    }

    /// Q6, Q7: 3,000 random texts made of syntax-heavy pieces each parse, within linear work, into clauses that
    /// are the typed characters at their spans (a word is its slice, a prefix its slice less trailing stars, a
    /// phrase lies inside its quotes, a modifier starts with its name). Fails if the parser invents, reorders or
    /// rewrites characters (engine syntax could then appear), or if its work grows faster than the text.
    @Test func randomTextsReadAsTheirOwnCharactersWithLinearWork() throws {
        // Arrange
        let context = try LanguageFixture.context()
        var generator = SplitMix64(seed: 0x51A9_2026)
        let texts = (0..<3_000).map { _ in
            (0..<Int.random(in: 0...60, using: &generator)).map { _ in Self.pieces.randomElement(using: &generator) ?? "" }
                .joined()
        }

        // Act
        let results = texts.map { text in
            var parsing = SearchQueryParsing(text: text, dates: context)
            return (parsing.run(), parsing.work)
        }

        // Assert
        let failures = results.flatMap { query, work in
            Self.violations(of: query) + (work <= Self.workBound(query.text) ? [] : ["work \(work) for \(query.text.unicodeScalars.count)"])
        }
        #expect(failures.isEmpty, "\(failures.prefix(5))")
    }

    /// The mebibyte texts: quotes only, one long word ending in a colon, one long unclosed value.
    private static let mebibyteTexts = [
        String(repeating: "\"", count: 1 << 20),
        String(repeating: "x", count: 1 << 20) + ":y",
        "from:\"" + String(repeating: "a", count: 1 << 20),
    ]

    /// What each mebibyte text reads as.
    private static let mebibyteMeanings: [[[SearchClauseMeaning]]] = [
        [], [[Clause.word(String(repeating: "x", count: 1 << 20) + ":y")]],
        [[Clause.filter(.from(.name(String(repeating: "a", count: 1 << 20))))]],
    ]

    /// Q6: each hostile text of a mebibyte parses within linear work into what it means. Fails if the parser's
    /// work grows faster than the text (an earlier parser looked ahead for a closing quote at every quote) or it
    /// fails.
    @Test(arguments: 0..<3) func megabyteTextsParseWithinLinearWork(_ number: Int) throws {
        // Arrange
        var parsing = SearchQueryParsing(text: Self.mebibyteTexts[number], dates: try LanguageFixture.context())

        // Act
        let query = parsing.run()

        // Assert
        #expect(parsing.work <= Self.workBound(Self.mebibyteTexts[number]))
        #expect(query.meaning == Self.mebibyteMeanings[number])
    }

    /// Q6: texts of many clauses (a quote in every third scalar, minus signs, stars, thousands of `OR`s and of
    /// modifiers, curly quotes) parse within linear work. Fails if any shape makes the work grow faster than the
    /// text.
    @Test func manyClauseTextsParseWithinLinearWork() throws {
        // Arrange
        let context = try LanguageFixture.context()
        let texts = [
            String(repeating: "\"a ", count: 1 << 14),
            String(repeating: "-", count: 1 << 16),
            String(repeating: "- ", count: 1 << 15),
            String(repeating: "*", count: 1 << 16),
            String(repeating: "a OR ", count: 1 << 13),
            String(repeating: "OR ", count: 1 << 14),
            String(repeating: "from:@user ", count: 1 << 12),
            String(repeating: "“”", count: 1 << 15),
        ]

        // Act
        let results = texts.map { text in
            var parsing = SearchQueryParsing(text: text, dates: context)
            return (parsing.run(), parsing.work)
        }

        // Assert
        let over = results.enumerated().filter { $0.element.1 > Self.workBound(texts[$0.offset]) }.map(\.offset)
        #expect(over.isEmpty)
        #expect(results[4].0.groups.count == 1 && results[4].0.groups[0].clauses.count == 1 << 13)
        #expect(results[6].0.groups.count == 1 << 12)
    }

    /// Q5, Q8 at scale: 5,000 different senders join one requirement and 5,000 identical date clauses count once,
    /// in one parse each. Fails if joining or de-duplicating drops a sender or keeps a duplicate.
    @Test func thousandsOfModifiersJoinIntoFewRequirements() throws {
        // Arrange
        let text = (0..<5_000).map { "from:@u\($0) before:2026-11-16" }.joined(separator: " ")

        // Act
        let requirements = try LanguageFixture.parse(text).requirements

        // Assert
        #expect(requirements.count == 2)
        #expect(requirements.first?.alternatives.count == 5_000)
        #expect(requirements.last?.alternatives.count == 1)
    }
}
