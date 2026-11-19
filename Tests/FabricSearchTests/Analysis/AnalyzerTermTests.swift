import Testing

@testable import FabricSearch
@testable import FabricSearchEngine

/// The term side of the search analyser: what a typed term finds among a document's tokens, and with what grade
/// (search spec M3 to M24, R4's grades). `TermMatch` applies the meaning the interface gives the alternatives, so each
/// case says whether a typed term finds a text and how well. Each test names the statement it holds and the mistake it
/// fails on.
struct AnalyzerTermTests {
    private let analyzer = SearchAnalyzer(forms: TableWordForms.standard)

    /// One typed term against one text, and the grade it must find it with (nil: it must not find it).
    private struct Case: CustomStringConvertible {
        let typed: String
        let text: String
        let beginning: Bool
        let expected: MatchGrade?

        init(_ typed: String, in text: String, beginning: Bool = false, _ expected: MatchGrade?) {
            self.typed = typed
            self.text = text
            self.beginning = beginning
            self.expected = expected
        }

        var description: String { "\(typed.debugDescription) in \(text.debugDescription)\(beginning ? " (beginning)" : "")" }
    }

    /// The cases whose grade differs from the expected one.
    private func mismatches(_ cases: [Case]) -> [String] {
        cases.compactMap { item in
            let found = TermMatch.grade(analyzer.term(item.typed, beginning: item.beginning), in: analyzer.document(item.text))
            return found == item.expected ? nil : "\(item): \(found.map { "\($0)" } ?? "nothing"), expected \(item.expected.map { "\($0)" } ?? "nothing")"
        }
    }

    /// The owner's first report, M9: `search` never finds "research", "researcher" or "searchlight" as a word, typed
    /// whole or while typing; it finds "Search" and "search,"; while typing it finds "searchlight" by its beginning
    /// only. Fails on any substring or inner match.
    @Test func ownersFirstReportSearchNeverFindsResearch() {
        // Arrange
        let cases = [
            Case("search", in: "the research is done", nil), Case("search", in: "the research is done", beginning: true, nil),
            Case("search", in: "researcher notes", nil), Case("search", in: "researcher notes", beginning: true, nil),
            Case("search", in: "searchlight", nil), Case("search", in: "searchlight", beginning: true, .beginning),
            Case("search", in: "Search results", .accented), Case("search", in: "we search, daily", .accented),
        ]

        // Act
        let wrong = mismatches(cases)

        // Assert
        #expect(wrong == [])
    }

    /// The owner's second report, M17, M24: a single character yields only whole-word alternatives, never a beginning,
    /// so it finds a message only where it is a word or a whole part. Fails if one letter matches inside words.
    @Test func ownersSecondReportOneLetterIsAWholeWordOnly() {
        // Arrange
        let letters = ["s", "a", "x", "5"]
        let cases = [
            Case("s", in: "searching sessions", beginning: true, nil), Case("a", in: "a plan", .accented),
            Case("x", in: "an x-ray", .part),
        ]

        // Act
        let terms = letters.map { analyzer.term($0, beginning: true) }
        let wrong = mismatches(cases)

        // Assert
        for (letter, term) in zip(letters, terms) {
            let probe = letter + SearchAnalyzer.accentSeparator
            #expect(term.alternatives.allSatisfy { $0.grade != .beginning && ($0.token.text == letter || $0.token.text == probe) }, "\(letter)")
            #expect(term.parts.isEmpty)
        }
        #expect(wrong == [])
    }

    /// M9: a compound term matches the same compound, or its words in order joined by any joiner or a space; M10: it
    /// does not match the letters and digits written together, nor the reverse. Fails if compounds match loosely.
    @Test func m9CompoundTermMatchesItsPartsInOrder() {
        // Arrange
        let cases = [
            Case("PR-1234", in: "fixed in PR-1234", .folded), Case("PR-1234", in: "fixed in pr_1234", .folded),
            Case("PR-1234", in: "fixed in PR 1234", .folded), Case("PR-1234", in: "fixed in PR1234", nil),
            Case("PR1234", in: "fixed in PR-1234", nil), Case("PR-1234", in: "1234 PR", nil),
        ]

        // Act
        let wrong = mismatches(cases)

        // Assert
        #expect(wrong == [])
    }

    /// M11, R4: one word finds a compound that holds it as a whole part, graded below the word itself. Fails if parts
    /// rank as words or are not found.
    @Test func m11PartsAreFoundAndGradedBelowWords() {
        // Arrange
        let cases = [
            Case("snake", in: "use snake_case", .part), Case("user", in: "call getUserName", .part),
            Case("1234", in: "PR-1234", .part), Case("acme", in: "https://github.com/acme/api/pull/1234", .part),
            Case("snake", in: "a snake", .accented),
        ]

        // Act
        let wrong = mismatches(cases)

        // Assert
        #expect(wrong == [])
        #expect(MatchGrade.part < MatchGrade.folded)
    }

    /// M12: a term finds other forms of the same word, graded as a form; derived words are other words. Fails if forms
    /// are missing or graded as the word.
    @Test func m12FormsMatchAndRankBelowTheWord() {
        // Arrange
        let cases = [
            Case("search", in: "searching now", .form), Case("searching", in: "a search", .form), Case("run", in: "she ran", .form),
            Case("child", in: "the children", .form), Case("search", in: "a searcher", nil),
        ]

        // Act
        let wrong = mismatches(cases)

        // Assert
        #expect(wrong == [])
    }

    /// The either-side rule (search-word-forms-apple, finding 4): `Haus` finds "Häuser" although the system reads
    /// `Haus` alone as "Hau", because the term as written equals the message word's form; and `Häuser` finds "Haus".
    /// Fails if forms are compared with forms only.
    @Test func eitherSideRuleSurvivesAWrongFormOutOfContext() {
        // Arrange
        let cases = [
            Case("Haus", in: "die Häuser", .form), Case("Häuser", in: "das Haus", .form), Case("suchen", in: "sie suchte", .form),
        ]

        // Act
        let wrong = mismatches(cases)

        // Assert
        #expect(wrong == [])
    }

    /// A word the forms do not know is matched as written, and only so (besides the accent probe of its first two
    /// letters). Fails if it gets an invented form.
    @Test func unknownWordIsMatchedAsWritten() {
        // Arrange
        let typed = "flurbing"

        // Act
        let term = analyzer.term(typed, beginning: false)
        let wrong = mismatches([Case(typed, in: "we were flurbing", .accented)])

        // Assert
        let asWritten = term.alternatives.filter { !($0.token.mark == .accented && $0.beginning) }
        #expect(asWritten.map(\.token.text).allSatisfy { $0 == "flurbing" })
        #expect(wrong == [])
    }

    /// M15, M16: with `beginning`, a term of three letters or more also finds words that begin with it, graded as a
    /// beginning; without it, it does not. M17: one or two letters never match a beginning.
    @Test func m15BeginningFromThreeLettersOnly() {
        // Arrange
        let cases = [
            Case("deploy", in: "the deployment", nil), Case("deploy", in: "the deployment", beginning: true, .beginning),
            Case("dep", in: "the deployment", beginning: true, .beginning), Case("de", in: "the deployment", beginning: true, nil),
            Case("go", in: "went home", beginning: true, .form),
        ]

        // Act
        let wrong = mismatches(cases)

        // Assert
        #expect(wrong == [])
    }

    /// M18, R4: a term finds the spelling it was typed in with the best grade and the other spelling folded, both ways:
    /// `café` finds "café" at 10 and "cafe" at 9; `cafe` finds "cafe" at 10 and "café" at 9 (the accent probe), and so do
    /// `ecole` and `école`, whose accent is on the first letter. Fails if accents decide a match, or the spelling as
    /// typed cannot outrank the other. `AnalyzerSearchFileTests` holds the same through the search file's match plan.
    @Test func m18AccentsNeverDecideButRank() {
        // Arrange
        let cases = [
            Case("café", in: "un café", .accented), Case("café", in: "a cafe", .folded), Case("cafe", in: "un café", .folded),
            Case("cafe", in: "a cafe", .accented), Case("strasse", in: "Straße", .accented),
            Case("ecole", in: "une école", .folded), Case("ecole", in: "une ecole", .accented),
            Case("école", in: "une école", .accented), Case("école", in: "une ecole", .folded),
            Case("cafe", in: "la cafétéria", nil),
        ]

        // Act
        let wrong = mismatches(cases)

        // Assert
        #expect(wrong == [])
        #expect(MatchGrade.folded < MatchGrade.accented)
    }

    /// M17, M24, a coworker's name: a typed word's own base form shorter than three letters is never searched, so
    /// "Ana", whose base form the system gives as "an", lists no message that only holds "an" (and so marks no "an");
    /// a three-letter base form still matches either way, and `go` still finds "went" by the message word's form
    /// (M17's own example). Fails if a typed word's short base form is searched, or a message word loses its form.
    @Test func shortBaseFormsAreNeverSearched() {
        // Arrange
        let cases = [
            Case("Ana", in: "an apple a day", nil), Case("Ana", in: "Ana wrote it", .accented),
            Case("run", in: "she ran", .form), Case("ran", in: "we run daily", .form), Case("go", in: "we went home", .form),
        ]

        // Act
        let wrong = mismatches(cases)

        // Assert
        #expect(wrong == [])
    }

    /// M24: one or two letters never match inside a longer word: "i" does not find "iPhone", nor "os" "iOS"; a
    /// camelCase part of three letters or more still matches, and one letter still finds a compound's own word
    /// ("x" in "x-ray") as a part. Fails if a camelCase part shorter than three letters is indexed.
    @Test func oneOrTwoLettersNeverMatchInsideALongerWord() {
        // Arrange
        let cases = [
            Case("i", in: "my new iPhone", nil), Case("os", in: "on iOS now", nil), Case("phone", in: "my new iPhone", .part),
            Case("x", in: "an x-ray", .part),
        ]

        // Act
        let wrong = mismatches(cases)

        // Assert
        #expect(wrong == [])
    }

    /// M19: case never decides.
    @Test func m19CaseNeverDecides() {
        // Arrange
        let cases = [Case("SEARCH", in: "search", .accented), Case("search", in: "SEARCH", .accented)]

        // Act
        let wrong = mismatches(cases)

        // Assert
        #expect(wrong == [])
    }

    /// M3: a number finds itself written with or without group separators; a decimal point is part of the number.
    @Test func m3NumbersMatchWithAndWithoutSeparators() {
        // Arrange
        let cases = [
            Case("1000", in: "costs 1,000", .folded), Case("1,000", in: "costs 1,000", .accented), Case("1,000", in: "costs 1000", .folded),
            Case("3.14", in: "pi is 3.14", .accented), Case("314", in: "pi is 3.14", nil),
        ]

        // Act
        let wrong = mismatches(cases)

        // Assert
        #expect(wrong == [])
    }

    /// M5: a user ID finds the mention as a whole; its local part finds it as a part; an email address the same.
    @Test func m5MentionsAndAddressesMatchWholeAndByPart() {
        // Arrange
        let cases = [
            Case("@alice:example.org", in: "ping @alice:example.org", .folded), Case("alice", in: "ping @alice:example.org", .part),
            Case("ava@example.org", in: "mail ava@example.org", .folded),
        ]

        // Act
        let wrong = mismatches(cases)

        // Assert
        #expect(wrong == [])
    }

    /// M6: an emoji finds the same emoji with any skin tone (a skin tone is not an accent: both grade as written).
    @Test func m6EmojiMatchesAnySkinTone() {
        // Arrange
        let cases = [Case("👍", in: "👍🏽", .accented), Case("👍🏿", in: "👍", .accented)]

        // Act
        let wrong = mismatches(cases)

        // Assert
        #expect(wrong == [])
    }

    /// M20: Chinese and Japanese terms match by character sequence anywhere in a run, across the system's word cuts;
    /// one character finds it anywhere; a term of three characters or more is the phrase of its pairs.
    @Test func m20HanAndKanaMatchByCharacterSequence() {
        // Arrange
        let cases = [
            Case("検索", in: "全文検索のテスト", .folded), Case("全文検索", in: "全文検索のテスト", .folded), Case("文検", in: "全文検索のテスト", .folded),
            Case("索", in: "全文検索のテスト", .folded), Case("部屋", in: "この部屋は", .folded), Case("検査", in: "全文検索のテスト", nil),
        ]

        // Act
        let wrong = mismatches(cases)

        // Assert
        #expect(wrong == [])
    }

    /// M21: a Latin word typed alone finds it between Japanese characters.
    @Test func m21LatinFoundInsideJapanese() {
        // Arrange
        let cases = [Case("Slack", in: "Slackで検索", .accented)]

        // Act
        let wrong = mismatches(cases)

        // Assert
        #expect(wrong == [])
    }

    /// M22: a Korean term finds a word that begins with it, never the inside of one.
    @Test func m22KoreanMatchesAWordsBeginning() {
        // Arrange
        let cases = [
            Case("학교", in: "학교에서 공부해요", .part), Case("학교", in: "대학교", nil), Case("학교에서", in: "학교에서 공부해요", .accented),
        ]

        // Act
        let wrong = mismatches(cases)

        // Assert
        #expect(wrong == [])
    }

    /// Several typed words are a phrase of their parts (Q3's adjacency), and a word with a compound beside it is not
    /// matched as that compound alone. Fails if a several-word term matches its words anywhere.
    @Test func severalWordsMatchAsAPhrase() {
        // Arrange
        let cases = [
            Case("release notes", in: "the release notes are out", .folded), Case("release notes", in: "notes from the release", nil),
            Case("fix PR-1234", in: "PR-1234", nil), Case("fix PR-1234", in: "we fix PR-1234", .folded),
        ]

        // Act
        let wrong = mismatches(cases)

        // Assert
        #expect(wrong == [])
    }

    /// An empty or punctuation-only term has no alternatives and finds nothing.
    @Test func emptyTermFindsNothing() {
        // Arrange
        let typed = ["", "--"]

        // Act
        let terms = typed.map { analyzer.term($0, beginning: true) }

        // Assert
        #expect(terms.allSatisfy { $0 == AnalyzedTerm(alternatives: [], parts: []) })
    }
}
