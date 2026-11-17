import Foundation
import Testing

@testable import FabricSearch

/// The search language's grammar (search spec 2.1, Q1 to Q9, M15): what each clause of the typed text reads as,
/// and where it stood.
struct QueryGrammarTests {
    /// Q1: spaces AND, an uppercase `OR` joins its neighbours and binds tighter than the spaces, a lowercase `or`
    /// is a word, and parentheses are characters. Fails if OR binds looser than AND, if `or` becomes an operator,
    /// or if `(` groups.
    @Test func orBindsTighterThanSpacesAndOnlyInCapitals() throws {
        // Arrange
        let texts = ["budget OR finance report", "budget or finance", "(budget OR finance) report", "a OR b OR c"]

        // Act
        let meanings = try texts.map { try LanguageFixture.parse($0).meaning }

        // Assert
        #expect(meanings[0] == [[Clause.word("budget"), Clause.word("finance")], [Clause.word("report")]])
        #expect(meanings[1] == [[Clause.word("budget")], [Clause.word("or")], [Clause.word("finance")]])
        #expect(meanings[2] == [[Clause.word("(budget"), Clause.word("finance)")], [Clause.word("report")]])
        #expect(meanings[3] == [[Clause.word("a"), Clause.word("b"), Clause.word("c")]])
    }

    /// Q1, reading of the grammar: an `OR` with no clause on one side and a second `OR` in a row are ignored, and
    /// `-OR` and `ORe` are words. Fails if a dangling `OR` becomes a word that every result must hold, or joins
    /// nothing into a group.
    @Test func orWithoutTwoNeighboursIsIgnored() throws {
        // Arrange
        let texts = ["OR budget", "budget OR", "a OR OR b", "-OR ORe"]

        // Act
        let queries = try texts.map(LanguageFixture.parse)

        // Assert
        #expect(queries[0].meaning == [[Clause.word("budget")]])
        #expect(LanguageFixture.kinds(queries[0]) == [.danglingOr])
        #expect(queries[1].meaning == [[Clause.word("budget")]])
        #expect(LanguageFixture.kinds(queries[1]) == [.danglingOr])
        #expect(queries[2].meaning == [[Clause.word("a"), Clause.word("b")]])
        #expect(LanguageFixture.kinds(queries[2]) == [.repeatedOr])
        #expect(queries[3].meaning == [[Clause.word("OR", excluded: true)], [Clause.word("ORe")]])
    }

    /// Q2, each example: a leading `-` excludes a word, a phrase, a person, a conversation and a `has:` value.
    /// Fails if the minus is kept as part of the word, or dropped.
    @Test func leadingMinusExcludesEachKindOfClause() throws {
        // Arrange
        let text = #"-report -"marketing report" -from:@bob -in:#random -has:link"#

        // Act
        let query = try LanguageFixture.parse(text)

        // Assert
        #expect(query.meaning == [
            [Clause.word("report", excluded: true)],
            [Clause.phrase("marketing report", excluded: true)],
            [Clause.filter(.from(.localpart("bob")), excluded: true)],
            [Clause.filter(.inConversation(.alias("#random")), excluded: true)],
            [Clause.filter(.has(.link), excluded: true)],
        ])
        #expect(query.diagnostics.isEmpty)
    }

    /// Q2: the minus excludes the clause it starts and no other, in plain clauses and inside an OR group.
    /// Deliberate mistake it catches: the minus applied to the wrong clause (the next one, or the whole group).
    @Test func minusExcludesOnlyItsOwnClause() throws {
        // Arrange
        let texts = ["alpha -beta gamma", "-alpha beta", "-a OR b", "a OR -b"]

        // Act
        let meanings = try texts.map { try LanguageFixture.parse($0).meaning }

        // Assert
        #expect(meanings[0] == [[Clause.word("alpha")], [Clause.word("beta", excluded: true)], [Clause.word("gamma")]])
        #expect(meanings[1] == [[Clause.word("alpha", excluded: true)], [Clause.word("beta")]])
        #expect(meanings[2] == [[Clause.word("a", excluded: true), Clause.word("b")]])
        #expect(meanings[3] == [[Clause.word("a"), Clause.word("b", excluded: true)]])
    }

    /// Q2: a `-` inside a word is part of it, a lone `-` is ignored, and `--x` excludes the word `-x`. Fails if
    /// `e-mail` splits or excludes `mail`, or if a lone minus excludes the next word.
    @Test func minusInsideAWordAndALoneMinus() throws {
        // Arrange
        let texts = ["e-mail PR-1234", "budget - report", "--x", "budget -"]

        // Act
        let queries = try texts.map(LanguageFixture.parse)

        // Assert
        #expect(queries[0].meaning == [[Clause.word("e-mail")], [Clause.word("PR-1234")]])
        #expect(queries[1].meaning == [[Clause.word("budget")], [Clause.word("report")]])
        #expect(queries[1].diagnostics == [SearchDiagnostic(kind: .loneMinus, span: QueryTextSpan(start: 7, end: 8))])
        #expect(queries[2].meaning == [[Clause.word("-x", excluded: true)]])
        #expect(queries[3].meaning == [[Clause.word("budget")]])
        #expect(LanguageFixture.kinds(queries[3]) == [.loneMinus])
    }

    /// Q3: a phrase keeps its words in the order typed, with what lies between them, its ends trimmed. Fails if
    /// the phrase is split into words or its order changed.
    @Test func phraseKeepsItsWordsInOrder() throws {
        // Arrange
        let texts = [#""report marketing""#, #""  marketing   report ""#]

        // Act
        let meanings = try texts.map { try LanguageFixture.parse($0).meaning }

        // Assert
        #expect(meanings[0] == [[Clause.phrase("report marketing")]])
        #expect(meanings[1] == [[Clause.phrase("marketing   report")]])
    }

    /// Q4, each example: text before a colon that is no modifier, a modifier with nothing after the colon, and a
    /// quoted modifier are text. Deliberate mistake it catches: an unknown modifier dropped silently instead of
    /// being read as text (`foo:bar` must stay a word every result holds).
    @Test func unknownModifiersAndEmptyValuesAreText() throws {
        // Arrange
        let text = #"10:30 a:b https://x.org note: TODO: foo:bar from: "from:alice""#

        // Act
        let query = try LanguageFixture.parse(text)

        // Assert
        #expect(query.meaning == [
            [Clause.word("10:30")], [Clause.word("a:b")], [Clause.word("https://x.org")], [Clause.word("note:")],
            [Clause.word("TODO:")], [Clause.word("foo:bar")], [Clause.word("from:")], [Clause.phrase("from:alice")],
        ])
        #expect(LanguageFixture.kinds(query) == [.modifierWithoutValue(.from)])
    }

    /// 2.1: a modifier's name is read without case, and its value runs from the first colon (a user ID's colon
    /// stays in the value). Fails if `FROM:` is text or the value is cut at its second colon.
    @Test func modifierNamesIgnoreCaseAndValuesKeepLaterColons() throws {
        // Arrange
        let text = "FROM:@alice:example.org In:#a:example.org has::eyes:"

        // Act
        let query = try LanguageFixture.parse(text)

        // Assert
        #expect(query.meaning == [
            [Clause.filter(.from(.userID("@alice:example.org")))],
            [Clause.filter(.inConversation(.alias("#a:example.org")))],
            [Clause.filter(.has(.emoji(.shortcode("eyes"))))],
        ])
    }

    /// 2.3, Q13: every modifier of the table, in any case, is read as a filter, and `to:` and `creator:` as
    /// modifiers Fabric does not have. Fails if a modifier is missing from the parser, or if a name is longer than
    /// the stretch of a word the parser searches for a modifier's colon.
    @Test func everyModifierNameIsRead() throws {
        // Arrange
        let names = SearchModifier.allCases.map(\.rawValue) + SearchModifier.allCases.map { $0.rawValue.uppercased() }

        // Act
        let modifiers = try names.map { Clause.onlyFilter(of: try LanguageFixture.parse($0 + ":x"))?.modifier }
        let unsupported = try ["to:x", "CREATOR:x"].map { LanguageFixture.kinds(try LanguageFixture.parse($0)) }

        // Assert
        #expect(modifiers == (SearchModifier.allCases + SearchModifier.allCases).map(Optional.some))
        #expect(unsupported == [[.unsupportedModifier(.to)], [.unsupportedModifier(.creator)]])
    }

    /// Q5: repeated people and conversations OR their values; repeated dates and `has:` AND; exclusions AND.
    /// Fails if `from:@ann from:@bob` requires both senders or `has:link has:image` either.
    @Test func repeatedModifiersCombineAsTheSpecSays() throws {
        // Arrange
        let texts = [
            "from:@ann from:@bob", "in:#a budget in:#b", "after:2026-08-31 before:2026-09-16", "has:link has:image",
            "-from:@ann -from:@bob", "type:pdf type:key",
        ]

        // Act
        let requirements = try texts.map { try LanguageFixture.parse($0).requirements.map(\.alternatives) }

        // Assert
        #expect(requirements[0] == [[Clause.filter(.from(.localpart("ann"))), Clause.filter(.from(.localpart("bob")))]])
        #expect(requirements[1] == [
            [Clause.filter(.inConversation(.alias("#a"))), Clause.filter(.inConversation(.alias("#b")))],
            [Clause.word("budget")],
        ])
        #expect(requirements[2].count == 2)
        #expect(requirements[3] == [[Clause.filter(.has(.link))], [Clause.filter(.has(.image))]])
        #expect(requirements[4] == [
            [Clause.filter(.from(.localpart("ann")), excluded: true)],
            [Clause.filter(.from(.localpart("bob")), excluded: true)],
        ])
        #expect(requirements[5] == [[Clause.filter(.fileType([.fileExtension("pdf")])), Clause.filter(.fileType([.fileExtension("key")]))]])
    }

    /// Q8: a clause typed twice counts once, words and phrases compared as the index folds them; the person's
    /// text keeps both. Fails if duplicates make two requirements or vanish from the clauses.
    @Test func duplicatedClausesCountOnce() throws {
        // Arrange
        let texts = ["budget Budget BUDGET", #""Café report" "cafe REPORT""#, "from:@ann from:@ann", "a OR a b"]

        // Act
        let queries = try texts.map(LanguageFixture.parse)

        // Assert
        #expect(queries[0].groups.count == 3)
        #expect(queries[0].requirements.map(\.alternatives) == [[Clause.word("budget")]])
        #expect(queries[1].requirements.map(\.alternatives) == [[Clause.phrase("Café report")]])
        #expect(queries[2].requirements.map(\.alternatives) == [[Clause.filter(.from(.localpart("ann")))]])
        #expect(queries[3].requirements.map(\.alternatives) == [[Clause.word("a")], [Clause.word("b")]])
    }

    /// Q7 (SEARCH-03): FTS5's operators, column filters, prefix marks and grouping are ordinary characters of
    /// words. Fails if any of them is read as an operator or dropped.
    @Test func engineSyntaxIsText() throws {
        // Arrange
        let text = "NEAR(a b) AND c NOT d OR e title:x ^f a+b {col}:x"

        // Act
        let query = try LanguageFixture.parse(text)

        // Assert
        #expect(query.meaning == [
            [Clause.word("NEAR(a")], [Clause.word("b)")], [Clause.word("AND")], [Clause.word("c")], [Clause.word("NOT")],
            [Clause.word("d"), Clause.word("e")], [Clause.word("title:x")], [Clause.word("^f")], [Clause.word("a+b")],
            [Clause.word("{col}:x")],
        ])
    }

    /// M15: `term*` is a prefix from three scalars, or one in CJK; shorter, it is the word `bu*`; extra stars are
    /// one; a star inside a word is a character. Fails if `bu*` becomes a prefix (one or two letters must never
    /// match word beginnings) or `deploy*` stays a word.
    @Test func trailingStarMakesAPrefixFromThreeScalars() throws {
        // Arrange
        let texts = ["deploy*", "bu*", "検*", "deploy**", "-deploy*", "de*ploy", "*"]

        // Act
        let queries = try texts.map(LanguageFixture.parse)

        // Assert
        #expect(queries[0].meaning == [[Clause.prefix("deploy")]])
        #expect(queries[1].meaning == [[Clause.word("bu*")]])
        #expect(LanguageFixture.kinds(queries[1]) == [.prefixTooShort])
        #expect(queries[2].meaning == [[Clause.prefix("検")]])
        #expect(queries[3].meaning == [[Clause.prefix("deploy")]])
        #expect(queries[4].meaning == [[Clause.prefix("deploy", excluded: true)]])
        #expect(queries[5].meaning == [[Clause.word("de*ploy")]])
        #expect(queries[6].meaning == [[Clause.word("*")]])
    }

    /// 2.1 reading: a quote opens a phrase only where a clause or a value starts; inside a word it is a
    /// character. Deliberate mistake it catches: a quote inside a word starting a phrase (`say"hello world"`
    /// must not become the phrase `hello world`).
    @Test func quoteInsideAWordIsACharacter() throws {
        // Arrange
        let texts = [#"say"hello world""#, #"12" screen"#, #"from:Ava"x"#]

        // Act
        let queries = try texts.map(LanguageFixture.parse)

        // Assert
        #expect(queries[0].meaning == [[Clause.word(#"say"hello"#)], [Clause.word(#"world""#)]])
        #expect(queries[0].diagnostics.isEmpty)
        #expect(queries[1].meaning == [[Clause.word(#"12""#)], [Clause.word("screen")]])
        #expect(queries[2].meaning == [[Clause.filter(.from(.name(#"Ava"x"#)))]])
    }

    /// 2.1 reading: an unclosed quote runs to the end (the phrase being typed), curly quotes are quotes, empty
    /// quotes are ignored, and a clause may follow a closing quote at once. Fails if an unclosed quote is lost or
    /// swallows less than the rest, or if `“…”` stays text.
    @Test func quotesUnclosedCurlyAndEmpty() throws {
        // Arrange
        let texts = [
            #""marketing rep"#, "“marketing report” “a”", "budget \"\" -\"\"", #""a"b"#, #"from:"Ava Chen" budget"#,
            #"from:"Ava Ch"#,
        ]

        // Act
        let queries = try texts.map(LanguageFixture.parse)

        // Assert
        #expect(queries[0].meaning == [[Clause.phrase("marketing rep")]])
        #expect(LanguageFixture.kinds(queries[0]) == [.unclosedQuote])
        #expect(queries[1].meaning == [[Clause.phrase("marketing report")], [Clause.phrase("a")]])
        #expect(queries[2].meaning == [[Clause.word("budget")]])
        #expect(LanguageFixture.kinds(queries[2]) == [.emptyPhrase, .emptyPhrase])
        #expect(queries[3].meaning == [[Clause.phrase("a")], [Clause.word("b")]])
        #expect(queries[4].meaning == [[Clause.filter(.from(.name("Ava Chen")))], [Clause.word("budget")]])
        #expect(queries[5].meaning == [[Clause.filter(.from(.name("Ava Ch")))]])
        #expect(LanguageFixture.kinds(queries[5]) == [.unclosedQuote])
    }

    /// Spans are UTF-16 offsets of the typed text, from the clause's minus to its closing quote, so the window
    /// can rewrite one clause. Fails if spans count characters or scalars (the emoji is two UTF-16 units) or
    /// leave out the minus or a quote.
    @Test func spansCoverEachClauseInUTF16() throws {
        // Arrange
        let text = #"👍 alpha  -"b c" from:"Ava Chen" x OR y"#

        // Act
        let query = try LanguageFixture.parse(text)

        // Assert
        let slices = query.indexedClauses.map { $0.clause.span.slice(of: text) }
        #expect(slices == ["👍", "alpha", #"-"b c""#, #"from:"Ava Chen""#, "x", "y"])
        #expect(query.indexedClauses[1].clause.span == QueryTextSpan(start: 3, end: 8))
        #expect(query.groups.last?.span.slice(of: text) == "x OR y")
    }

    /// Q6: parsing never fails: empty text, only spaces, only operators and only quotes all give a query, empty
    /// or not, with what was ignored said. Fails on a crash or on a clause made of nothing.
    @Test func degenerateTextsGiveAQuery() throws {
        // Arrange
        let texts = ["", "   \n\t", "- OR -", "\"\"\"", "\"", ":", "from:\"\""]

        // Act
        let queries = try texts.map(LanguageFixture.parse)

        // Assert
        #expect(queries[0].isEmpty && queries[0].diagnostics.isEmpty)
        #expect(queries[1].isEmpty)
        #expect(queries[2].isEmpty)
        #expect(LanguageFixture.kinds(queries[2]) == [.loneMinus, .danglingOr, .loneMinus])
        #expect(queries[3].isEmpty)
        #expect(queries[4].isEmpty)
        #expect(LanguageFixture.kinds(queries[4]) == [.unclosedQuote, .emptyPhrase])
        #expect(queries[5].meaning == [[Clause.word(":")]])
        #expect(queries[6].meaning == [[Clause.word("from:\"\"")]])
        #expect(LanguageFixture.kinds(queries[6]) == [.modifierWithoutValue(.from)])
    }
}
