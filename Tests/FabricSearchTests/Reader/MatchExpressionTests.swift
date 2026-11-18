import FabricCore
import FabricStore
import FabricTestScratchTesting
import Testing

@testable import FabricSearch
@testable import FabricSearchEngine

/// The MATCH expression the reader builds from a structured query (search engine options 4.5 step 2; spec Q1 to Q7,
/// SEARCH-03): what it says, what each phrase number stands for, and that nothing typed becomes FTS5 syntax.
@Suite(.scratchDirectory)
struct MatchExpressionTests {
    /// A term is the OR of its alternatives, each behind the text column; requirements AND; a filter is a field
    /// token of column `f`. Mistake caught: a filter left out of the expression (to be applied after the walk), or
    /// an alternative left out.
    @Test func termsAreOrsOfTheirAlternativesAndFiltersAreFieldTokens() throws {
        // Arrange
        let fixture = try ReaderFixture()
        let query = Q.all(Q.require(.term("budget", beginning: false)), Q.require(.sender(ReaderFixture.ann)))

        // Act
        let plan = try #require(MatchPlan(try fixture.engine(query)))

        // Assert
        #expect(plan.expression == #"((t : "budget" OR t : "\#u{3}budget")) AND (f : "s:@ann:fabric.test")"#)
        #expect(plan.phrases.map(\.role) == [.text(requirement: 0), .text(requirement: 0), .field])
        #expect(plan.phrases.map(\.grade) == [.folded, .form, .folded])
        #expect(plan.textRequirements == 1)
        #expect(plan.qualityCeiling == MatchGrade.folded.rawValue)
    }

    /// `budget OR finance` is one requirement; `-draft` goes behind NOT; `-a OR -b` (not both) is NOT (a AND b);
    /// several conversations of `in:` are one OR; the scope is one more requirement. Mistake caught: an exclusion
    /// written as a positive term, or `-a OR -b` read as "neither".
    @Test func orsExclusionsAndConversationsTakeTheirOwnShape() throws {
        // Arrange
        let fixture = try ReaderFixture()
        let query = Q.all(
            Q.any(.term("budget", beginning: false), .term("plan", beginning: false)),
            Q.require(.term("draft", beginning: false), excluded: true),
            QueryRequirement(anyOf: [
                QueryCondition(excluded: true, test: .sender(ReaderFixture.bob)), QueryCondition(excluded: true, test: .has(.link)),
            ]),
            Q.require(.conversation([ReaderFixture.quiet, ReaderFixture.daily])))

        // Act
        let plan = try #require(MatchPlan(try fixture.engine(query, scope: .rooms(SearchRooms(single: ReaderFixture.other)))))

        // Assert
        #expect(
            plan.expression
                == #"((t : "budget" OR t : "\#u{3}budget") OR (t : "plan" OR t : "\#u{3}plan")) AND (f : "c:!daily:fabric.test" OR f : "c:!quiet:fabric.test") AND (f : "c:!other:fabric.test") NOT (((t : "draft" OR t : "\#u{3}draft")) OR (f : "s:@bob:fabric.test" AND f : "k:0"))"#
        )
        #expect(plan.phrases.filter { $0.role == .excluded }.count == 4)
    }

    /// A phrase is one FTS5 string of its words joined by U+001F, which the tokenizer cuts back into the phrase; a
    /// beginning carries `*`. Mistake caught: a phrase
    /// written as separate terms (any order, any distance), or `term*` matched as a whole word.
    @Test func phrasesAndBeginningsAreWrittenAsFTS5PhrasesAndPrefixes() throws {
        // Arrange
        let fixture = try ReaderFixture()
        let query = Q.all(Q.require(.phrase("Release notes")), Q.require(.term("dep", beginning: true)))

        // Act
        let plan = try #require(MatchPlan(try fixture.engine(query)))

        // Assert
        #expect(plan.expression == #"(t : "release\#u{1F}notes") AND ((t : "dep" OR t : "\#u{3}dep" OR t : "dep" *))"#)
        #expect(plan.phrases.map(\.length) == [2, 1, 1, 1])
        #expect(plan.phrases.map(\.beginning) == [false, false, false, true])
        #expect(plan.phrases[3].grade == .beginning)
    }

    /// Text that is FTS5 syntax stays text: quotes are doubled inside a string, and operators, columns, stars,
    /// parentheses and carets are characters of a token, which the index runs without a syntax error and matches
    /// only as the token itself (SEARCH-03, Q7). Mistake caught: a token written unquoted, or a quote not doubled.
    @Test func typedSyntaxIsNeverIndexSyntax() throws {
        // Arrange
        let fixture = try ReaderFixture()
        try fixture.add("NOT budget OR plan", daysAgo: 1)
        let quote = "\u{22}"
        let hostile = ["a\u{22} OR \u{22}b", "NOT", "OR", "t:x", "(", "^start", "NEAR(a b)", quote, "*"]
        let tokens = hostile.map { IndexToken(position: 0, mark: .word, text: $0) }
        let query = EngineQuery(
            requirements: tokens.map { token in
                EngineRequirement(anyOf: [
                    EngineCondition(
                        excluded: false,
                        clause: .term(AnalyzedTerm(alternatives: [TermAlternative(token: token, beginning: false, grade: .folded)], parts: [])))
                ])
            }, keys: nil, order: .newest)
        let reader = SearchFileReader(store: fixture.file, authority: StoreAgrees(), clock: StillClock(now: ReaderFixture.now), words: StandInAnalyzer())

        // Act
        let plan = try #require(MatchPlan(query))
        let page = try reader.page(EngineRequest(query: query, cursor: nil, pageSize: 30), use: ReaderFixture.noUse)

        // Assert
        #expect(plan.expression.contains("t : \u{22}a\u{22}\u{22} OR \u{22}\u{22}b\u{22}"))
        #expect(plan.expression.contains("t : " + String(repeating: quote, count: 4)))
        #expect(page.hits.isEmpty)
    }

    /// A filter the index keeps no token for, an exclusion ORed with a term, and a query of exclusions alone are
    /// refused by name, never answered by dropping them. Mistake caught: `mentions:` silently ignored.
    @Test func whatTheIndexCannotAnswerIsRefusedByName() throws {
        // Arrange
        let fixture = try ReaderFixture()
        let mentions = Q.all(Q.require(.term("budget", beginning: false)), Q.require(.mentions(ReaderFixture.ann)))
        let mixed = Q.all(
            QueryRequirement(anyOf: [
                QueryCondition(excluded: false, test: .term("budget", beginning: false)),
                QueryCondition(excluded: true, test: .term("draft", beginning: false)),
            ]))
        let onlyExcluded = Q.all(Q.require(.term("draft", beginning: false), excluded: true))

        // Act
        let results = [mentions, mixed, onlyExcluded].map { query in Result { try fixture.engine(query) } }

        // Assert
        #expect(throws: SearchQueryGap.notInIndex(.mentions(ReaderFixture.ann))) { try results[0].get() }
        #expect(throws: SearchQueryGap.exclusionInsideOr) { try results[1].get() }
        #expect(throws: SearchQueryGap.nothingToMatch) { try results[2].get() }
    }

    /// Dates become key bounds with O2's ends: `before:` keeps keys below the day's first, `after:` from the next
    /// day's first. Mistake caught: the day typed kept.
    @Test func datesBecomeKeyBounds() throws {
        // Arrange
        let fixture = try ReaderFixture()
        let start = ReaderFixture.now - 10 * ReaderFixture.day
        let end = ReaderFixture.now - 2 * ReaderFixture.day
        let query = Q.all(Q.require(.term("budget", beginning: false)), Q.require(.time(notBefore: start, before: end)))

        // Act
        let keys = try #require(try fixture.engine(query).keys)

        // Assert
        #expect(keys.lower == SearchDocKey(rawValue: start << 16))
        #expect(keys.upper == SearchDocKey(rawValue: (end << 16) - 1))
    }
}
