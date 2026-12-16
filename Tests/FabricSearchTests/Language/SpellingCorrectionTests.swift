import FabricCore
import Foundation
import Testing

@testable import FabricSearch
@testable import FabricSearchEngine

/// Spelling help's pure part (search spec T1 to T7, design SP1 to SP12 in `docs/research/search-spelling-help.md`):
/// the word list, the bounded distance with neighbouring swaps, the counted and capped comparison, the corrected query
/// and what the page offers, over word lists given here.
struct SpellingCorrectionTests {
    /// SP6, SP10: "throguh" is one edit from "through", so a seven-letter word with two neighbouring letters swapped
    /// is corrected, and only the words of a length within the allowed distance are compared. Fails if a swap counts
    /// as two edits (a replacement each), or if words of every length are compared.
    @Test func transpositionIsOneEdit() {
        // Arrange
        let lexicon = Self.lexicon(["through": 5, "thru": 9, "throughputting": 9])
        var cells = 0
        var work = CorrectionWork()

        // Act
        let distance = SpellingDistance.distance(
            Self.scalars("throguh"), Self.scalars("through"), limit: 1, cells: &cells)
        let found = lexicon.corrections(of: UserText("throguh"), work: &work)

        // Assert
        #expect(distance == 1)
        #expect(found == [Self.correction("through", 5, 1)])
        #expect(work.comparisons == 1)
    }

    /// SP4, SP6, T1: a word of five to eight letters is corrected by one edit only, a word of four letters is never
    /// corrected, and the typed word is folded first. Fails on a wrong bound: "seach" must find "search" but not
    /// "sketch" (two edits), "cntnt" (five letters) must not find "content" and "deplymnt" (eight) must not find
    /// "deployment" (two edits each), "sech" must not find "sect"; and fails if "Seach" or "SÉACH" is compared
    /// unfolded.
    @Test func distanceOneFromFiveToEightLetters() {
        // Arrange
        let lexicon = Self.lexicon(["search": 9, "sketch": 9, "sect": 4, "content": 9, "deployment": 9])
        var cells = 0

        // Act
        let words = ["seach", "Seach", "SÉACH", "cntnt", "deplymnt", "sech"]
        let found = words.map { Self.corrections($0, in: lexicon) }
        let cntntDistance = SpellingDistance.distance(
            Self.scalars("cntnt"), Self.scalars("content"), limit: 2, cells: &cells)

        // Assert
        let search = [Self.correction("search", 9, 1)]
        #expect(found == [search, search, search, [], [], []])
        #expect(cntntDistance == 2)
    }

    /// SP6, T1: a word of nine letters or more is corrected by up to two edits. Fails if the bound stays at one:
    /// "excepshions" is two edits from "exceptions", "deplymnet" (nine letters) an insertion and a swap from
    /// "deployment".
    @Test func distanceTwoFromNineLetters() {
        // Arrange
        let lexicon = Self.lexicon(["exceptions": 7, "deployment": 3])

        // Act
        let excepshions = Self.corrections("excepshions", in: lexicon)
        let deplymnet = Self.corrections("deplymnet", in: lexicon)

        // Assert
        #expect(excepshions == [Self.correction("exceptions", 7, 2)])
        #expect(deplymnet == [Self.correction("deployment", 3, 2)])
    }

    /// The bound uses letters typed. A nine-letter candidate cannot give an eight-letter query a second edit.
    @Test(arguments: ["camelion": "chameleon", "hramonca": "harmonica"])
    func aLongerCandidateDoesNotRaiseTheTypedWordsEditLimit(typed: String, candidate: String) {
        // Arrange
        let lexicon = Self.lexicon([candidate: 4])
        var cells = 0

        // Act
        let distance = SpellingDistance.distance(Self.scalars(typed), Self.scalars(candidate), limit: 2, cells: &cells)
        let found = Self.corrections(typed, in: lexicon)

        // Assert
        #expect(typed.count == 8)
        #expect(distance == 2)
        #expect(found.isEmpty)
    }

    /// SP4, SP11, T8: numbers, words with a digit, compounds, excluded words, beginnings, words over 32 letters,
    /// Chinese, Japanese and Korean are never looked at, and a query with a quoted phrase or a filter anywhere is
    /// never corrected at all. Fails if any of them yields a word to correct, or if a plain query yields none.
    @Test func neverCorrectsNumbersCompoundsDigitsPhrasesExclusionsBeginningsOrCJK() throws {
        // Arrange
        let texts = [
            "seach", "seach notes", "12345", "seach2", "pr-seach", "-seach", "seach*", #""seach""#,
            #"seach "release notes""#, "seach in:#general", "from:seach", "検索検索検索", "검색어입니다",
            "abcdefghijklmnopqrstuvwxyzabcdefg",
        ]

        // Act
        let words = try texts.map { text in
            SpellingHelp.correctableWords(in: try LanguageFixture.parse(text)).map(\.word)
        }

        // Assert
        #expect(words == [["seach"], ["seach", "notes"], [], [], [], [], [], [], [], [], [], [], [], []])
    }

    /// SP7: the candidate in the most messages wins, then the nearer, then the earlier in code-point order, whatever
    /// order the word list came in. Fails if the list's order, or code-point order alone, decides.
    @Test func mostFrequentWinsThenNearerThenCodePointOrder() {
        // Arrange
        let contentFirst = Self.lexicon(["content": 10, "consent": 4])
        let consentFirst = Self.lexicon(["consent": 10, "content": 4])
        let tied = Self.lexicon(["content": 5, "consent": 5])
        let tiedReversed = Self.lexicon(["consent": 5, "content": 5])
        let nearer = Self.lexicon(["abcdefghaa": 5, "abcdefghik": 5])

        // Act
        let results = [
            Self.corrections("conent", in: contentFirst), Self.corrections("conent", in: consentFirst),
            Self.corrections("conent", in: tied), Self.corrections("conent", in: tiedReversed),
            Self.corrections("abcdefghij", in: nearer),
        ]

        // Assert
        #expect(results == [
            [Self.correction("content", 10, 1), Self.correction("consent", 4, 1)],
            [Self.correction("consent", 10, 1), Self.correction("content", 4, 1)],
            [Self.correction("consent", 5, 1), Self.correction("content", 5, 1)],
            [Self.correction("consent", 5, 1), Self.correction("content", 5, 1)],
            [Self.correction("abcdefghik", 5, 1), Self.correction("abcdefghaa", 5, 2)],
        ])
    }

    /// SP7: a word the index holds, in at least as many messages as the best candidate, is never corrected; a
    /// candidate in fewer messages than the typed word is never offered. Fails if a word of the account is corrected
    /// away to an equally common one.
    @Test func aWordTheIndexHoldsIsNotCorrectedAway() {
        // Arrange
        let equal = Self.lexicon(["lease": 6, "least": 6])
        let rarer = Self.lexicon(["lease": 2, "least": 9])
        let mixed = Self.lexicon(["lease": 6, "least": 9, "leash": 3])

        // Act
        let results = [
            Self.corrections("lease", in: equal), Self.corrections("lease", in: rarer),
            Self.corrections("lease", in: mixed),
        ]

        // Assert
        #expect(results == [[], [Self.correction("least", 9, 1)], [Self.correction("least", 9, 1)]])
    }

    /// T3, T5, SP5, SP8: when the query as typed finds one or two messages, "Did you mean" is offered only if the
    /// corrected query finds at least three times as many; from three messages on, nothing is offered. Fails on a
    /// weaker factor or if a query that found enough is corrected.
    @Test func didYouMeanNeedsThreeTimesTheMessages() throws {
        // Arrange
        let correction = Self.correct(try LanguageFixture.parse("lease"), with: Self.lexicon(["lease": 2, "least": 9]))

        // Act
        let offers = [
            SpellingHelp.offer(typedFinds: 2, correctedFinds: 6, correction: correction),
            SpellingHelp.offer(typedFinds: 2, correctedFinds: 5, correction: correction),
            SpellingHelp.offer(typedFinds: 1, correctedFinds: 3, correction: correction),
            SpellingHelp.offer(typedFinds: 3, correctedFinds: 90, correction: correction),
        ]

        // Assert
        #expect(correction?.text == UserText("least"))
        #expect(offers == [.didYouMean(UserText("least")), nil, .didYouMean(UserText("least")), nil])
    }

    /// T4, T9, SP8, SP9: when the query as typed finds nothing, the corrected query's results are shown if it finds at
    /// least one message, each word of a several-word query corrected on its own and every other character kept; a
    /// word in no message is no correction, and a query the person chose to search as typed is never corrected
    /// again. Fails if an empty correction is shown, a word or a space of the query is lost, or the choice is undone.
    @Test func showingResultsForNeedsOneMessage() throws {
        // Arrange
        let seach = try LanguageFixture.parse("seach")
        let several = try LanguageFixture.parse("plese  seach notes")
        let once = Self.correct(seach, with: Self.lexicon(["search": 1]))
        let never = Self.correct(seach, with: Self.lexicon(["search": 0]))
        let both = Self.correct(several, with: Self.lexicon(["please": 4, "search": 2, "notes": 7]))

        // Act
        let offers = [
            SpellingHelp.offer(typedFinds: 0, correctedFinds: 1, correction: once),
            SpellingHelp.offer(typedFinds: 0, correctedFinds: 0, correction: once),
            SpellingHelp.offer(typedFinds: 0, correctedFinds: 1, correction: never),
            SpellingHelp.offer(typedFinds: 0, correctedFinds: 2, correction: both),
            SpellingHelp.offer(typedFinds: 0, correctedFinds: 1, correction: once, asTypedByChoice: true),
        ]

        // Assert
        #expect(never == nil)
        #expect(offers == [
            .showingResultsFor(UserText("search")), nil, nil, .showingResultsFor(UserText("please  search notes")), nil,
        ])
    }

    /// SP1, SP11: only bare written words are candidates: forms, accented spellings, parts and numbers (behind their
    /// mark's prefix), words with a digit, words under three letters and words over 32 letters are left out. Fails
    /// if a marked token is offered.
    @Test func onlyUnmarkedWordsOfTheIndexAreCandidates() {
        // Arrange
        let terms = [
            LexiconTerm(stored: TokenMark.form.storagePrefix + "seach", messages: 50),
            LexiconTerm(stored: TokenMark.accented.storagePrefix + "séach", messages: 50),
            LexiconTerm(stored: TokenMark.part.storagePrefix + "seachy", messages: 50),
            LexiconTerm(stored: TokenMark.number.storagePrefix + "seach", messages: 50),
            LexiconTerm(stored: "seac1", messages: 50), LexiconTerm(stored: "se", messages: 50),
            LexiconTerm(stored: "abcdefghijklmnopqrstuvwxyzabcdefg", messages: 50),
            LexiconTerm(stored: "search", messages: 2),
        ]
        let lexicon = SpellingLexicon(terms)

        // Act
        let found = Self.corrections("seach", in: lexicon)

        // Assert
        #expect(found == [Self.correction("search", 2, 1)])
        #expect(lexicon.count == 1)
    }

    /// SP10, SP11: one query's comparisons share one budget of 200,000, each comparison within its band. On a word
    /// list of 150,000 words of one length, one word is compared with all of them and corrected; a query of two such
    /// words stops at 200,000 and gets no suggestion, though words one edit away are in the list. Fails if the cap is
    /// missing, if each word gets a budget of its own, or if the band is missing.
    @Test func comparisonsStopAtTheCapOnAHostileLexicon() throws {
        // Arrange
        let lexicon = SpellingLexicon((0..<150_000).map { LexiconTerm(stored: Self.sixLetters($0), messages: 1) })
        let query = try LanguageFixture.parse("zaaaaa zaaaab")
        var wordWork = CorrectionWork()
        var queryWork = CorrectionWork()

        // Act
        let found = lexicon.corrections(of: UserText("zaaaaa"), work: &wordWork)
        let corrected = SpellingCorrector.correct(query, with: lexicon, work: &queryWork)

        // Assert
        #expect(found.first == Self.correction("aaaaaa", 1, 1))
        #expect(wordWork.comparisons == 150_000)
        #expect(!wordWork.reachedCap)
        #expect(corrected == nil)
        #expect(queryWork.comparisons == SpellingLexicon.comparisonCap)
        #expect(queryWork.reachedCap)
        #expect(queryWork.cells <= SpellingLexicon.comparisonCap * 3 * 6)
    }

    /// SP3: the word list keeps at most its capacity of words, the most frequent first and ties in code-point order;
    /// the capacity is 300,000. Fails if the least frequent are kept or the order of the input decides.
    @Test func lexiconKeepsTheMostFrequentWordsAtItsCap() {
        // Arrange
        let terms = [
            LexiconTerm(stored: "echo", messages: 5), LexiconTerm(stored: "charlie", messages: 2),
            LexiconTerm(stored: "delta", messages: 9), LexiconTerm(stored: "alpha", messages: 5),
            LexiconTerm(stored: "bravo", messages: 9),
        ]

        // Act
        let lexicon = SpellingLexicon(terms, capacity: 3)
        let held = ["alpha", "bravo", "charlie", "delta", "echo"].map { lexicon.messages(holding: $0) }

        // Assert
        #expect(lexicon.count == 3)
        #expect(held == [5, 9, 0, 9, 0])
        #expect(SpellingLexicon.capacity == 300_000)
    }

    /// A word list of bare words and their message counts.
    private static func lexicon(_ words: KeyValuePairs<String, Int>) -> SpellingLexicon {
        SpellingLexicon(words.map { LexiconTerm(stored: $0.key, messages: $0.value) })
    }

    /// The corrections of `typed` in `lexicon`, with fresh work.
    private static func corrections(_ typed: String, in lexicon: SpellingLexicon) -> [SearchSuggestedWord] {
        var work = CorrectionWork()
        return lexicon.corrections(of: UserText(typed), work: &work)
    }

    /// The corrected query of `query` in `lexicon`, with fresh work.
    private static func correct(_ query: ParsedSearchQuery, with lexicon: SpellingLexicon) -> QueryCorrection? {
        var work = CorrectionWork()
        return SpellingCorrector.correct(query, with: lexicon, work: &work)
    }

    /// A correction to `word` in `messages` messages at `distance` edits.
    private static func correction(_ word: String, _ messages: Int, _ distance: Int) -> SearchSuggestedWord {
        SearchSuggestedWord(word: UserText(word), messages: messages, distance: distance)
    }

    /// The Unicode scalars of `text`.
    private static func scalars(_ text: String) -> [Unicode.Scalar] {
        Array(text.unicodeScalars)
    }

    /// The `number`th word of six lowercase letters in code-point order ("aaaaaa", "aaaaab", ...).
    private static func sixLetters(_ number: Int) -> String {
        var rest = number
        var letters: [Character] = []
        for _ in 0..<6 {
            letters.append(Character(Unicode.Scalar(UInt8(97 + rest % 26))))
            rest /= 26
        }
        return String(letters.reversed())
    }
}
