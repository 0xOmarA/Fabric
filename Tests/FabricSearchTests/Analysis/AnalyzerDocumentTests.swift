import FabricCore
import Testing

@testable import FabricSearch
@testable import FabricSearchEngine

/// The document side of the search analyser: which index tokens a message's text gives (search spec M1 to M14, M18 to
/// M23, O7). Each test names the statement it holds and the mistake it fails on. Word forms come from
/// `TableWordForms`, so these tests do not depend on the system's data; `AnalyzerSystemFormsTests` covers that.
struct AnalyzerDocumentTests {
    private let analyzer = SearchAnalyzer(forms: TableWordForms.standard)

    @Test func highlightingKeepsTheExactIndexedPositionsInAsciiAndUnicode() {
        // Arrange
        let texts = [
            "Call HTTPServer at https://arxiv.org/abs/2610.001 or read PR-1234, then ping the engineering folks.",
            String(repeating: "pup peg post ", count: 3_800),
            "👩🏽‍💻 café 🧪 日本語 review Déjà vu 👩‍👩‍👧‍👦 in the workspace",
        ].map { UserText($0) }

        // Act
        let ranges = texts.map { analyzer.wordRanges(of: $0) }

        // Assert
        #expect(ranges == texts.map { analyzer.wordRangesByAnalysis(of: $0) })
        #expect(ranges[1].count == 11_400)
    }

    private func tokens(_ text: String) -> [String] {
        analyzer.document(text).map(\.rendered)
    }

    /// M1: words are cut at Unicode word boundaries, folded, one position each; punctuation and spaces are never
    /// tokens. Fails if punctuation becomes a token or positions skip.
    @Test func m1WordsAreFoldedOnePositionEachWithoutPunctuation() {
        // Arrange
        let text = "Hello, WORLD!  Ok?"

        // Act
        let result = tokens(text)

        // Assert
        #expect(result == ["0:word:hello", "1:word:world", "2:word:ok"])
    }

    /// M2, M11: inside a compound joined by `-` each part is the word of its own position with a part mark beside it
    /// (the search file's contract), so the compound is the phrase of its words. Fails if compounds are not rebuilt,
    /// parts lose their positions, or a part's word comes after its mark.
    @Test func m2HyphenCompoundIsAWordAndItsPartsAreParts() {
        // Arrange
        let text = "PR-1234 done"

        // Act
        let result = tokens(text)

        // Assert
        #expect(result == ["0:word:pr", "0:part:pr", "1:word:1234", "1:part:1234", "2:word:done"])
    }

    /// M2: `_`, `.` and `+` join compounds too (the system's splitter cuts at them; `C++20` is the words `c` and `20`).
    @Test func m2UnderscoreDotAndPlusJoinCompounds() {
        // Arrange
        let texts = ["snake_case", "foo.bar.baz", "C++20"]

        // Act
        let results = texts.map(tokens)

        // Assert
        #expect(results == [
            ["0:word:snake", "0:part:snake", "1:word:case", "1:part:case"],
            ["0:word:foo", "0:part:foo", "1:word:bar", "1:part:bar", "2:word:baz", "2:part:baz"],
            ["0:word:c", "0:part:c", "1:word:20", "1:part:20"],
        ])
    }

    /// M2, O7: a camelCase or PascalCase word yields its parts at the word's own position; a run of capitals before a
    /// capitalised word breaks before its last capital. Fails if camelCase is not split, or split into letters.
    @Test func m2CamelCasePartsShareTheWordsPosition() {
        // Arrange
        let texts = ["getUserName", "HTTPServer", "iPhone"]

        // Act
        let results = texts.map(tokens)

        // Assert
        #expect(results == [
            ["0:word:getusername", "0:part:get", "0:part:user", "0:part:name"],
            ["0:word:httpserver", "0:part:http", "0:part:server"],
            ["0:word:iphone", "0:part:phone"],
        ])
    }

    /// M10, O7: letters and digits stay together: `PR1234` is one word with no parts. Fails if digits are split off.
    @Test func m10LettersAndDigitsStayTogether() {
        // Arrange
        let text = "PR1234 v2"

        // Act
        let result = tokens(text)

        // Assert
        #expect(result == ["0:word:pr1234", "1:word:v2"])
    }

    /// M3: a number with group separators is also indexed without them; a decimal point is not a separator.
    @Test func m3GroupedNumbersAlsoWithoutSeparators() {
        // Arrange
        let text = "1,000 12,345,678 3.14 1,00"

        // Act
        let result = tokens(text)

        // Assert
        #expect(result == [
            "0:word:1,000", "0:number:1000", "1:word:12,345,678", "1:number:12345678", "2:word:3.14", "3:word:1,00",
        ])
    }

    /// M4: a link is a compound of its visible text, with its host labels and path segments as parts.
    @Test func m4LinkIsACompoundOfItsParts() {
        // Arrange
        let text = "https://github.com/acme/api/pull/1234"

        // Act
        let result = tokens(text)

        // Assert
        #expect(result == [
            "0:word:https", "0:part:https", "1:word:github", "1:part:github", "2:word:com", "2:part:com", "3:word:acme",
            "3:part:acme", "4:word:api", "4:part:api", "5:word:pull", "5:part:pull", "6:word:1234", "6:part:1234",
        ])
    }

    /// M5: a user ID, an email address and a room address are compounds: each of their words is marked as a part.
    /// Fails if their words are not marked.
    @Test func m5UserIdEmailAndRoomAddressAreCompounds() {
        // Arrange
        let texts = ["@alice:example.org", "ava@example.org", "see #design-review"]

        // Act
        let results = texts.map(tokens)

        // Assert
        #expect(results == [
            ["0:word:alice", "0:part:alice", "1:word:example", "1:part:example", "2:word:org", "2:part:org"],
            ["0:word:ava", "0:part:ava", "1:word:example", "1:part:example", "2:word:org", "2:part:org"],
            ["0:word:see", "1:word:design", "1:part:design", "2:word:review", "2:part:review"],
        ])
    }

    /// M5: an `@` after a space makes the word after it a handle (a part); the word before it is a word of its own.
    @Test func m5AtSignStartsACompoundOnlyAfterANonLetter() {
        // Arrange
        let text = "hi @ben"

        // Act
        let result = tokens(text)

        // Assert
        #expect(result == ["0:word:hi", "1:word:ben", "1:part:ben"])
    }

    /// M6: an emoji is a word of its own, its skin tone and presentation selector folded away. Fails if a skin tone
    /// keeps two emoji apart.
    @Test func m6EmojiFoldsSkinToneAndSelector() {
        // Arrange
        let text = "👍🏽 👍 ❤️"

        // Act
        let result = tokens(text)

        // Assert
        #expect(result == ["0:word:👍", "1:word:👍", "2:word:❤"])
    }

    /// M12: a word the forms know gets its form as a token at its position; the form is left out when it equals the
    /// word, and a word with no form gets none. Fails if forms are missing, duplicated, or invented for a word the
    /// forms do not know.
    @Test func m12FormsSitAtTheWordsPosition() {
        // Arrange
        let text = "Searching children search flurbing"

        // Act
        let result = tokens(text)

        // Assert
        #expect(result == [
            "0:word:searching", "0:form:search", "1:word:children", "1:form:child", "2:word:search", "3:word:flurbing",
        ])
    }

    /// M18, M19: case is folded; a word with accents also gets its accented token, the folded word, U+001E and its
    /// accented spelling; ß folds to ss, and dotless ı folds to i in the word while its own spelling is kept in the
    /// accented token. Fails if accents are dropped without the accented token, kept in the word token, or if the
    /// accented token does not begin with the folded word and its separator.
    @Test func m18AccentedSpellingIsItsOwnToken() {
        // Arrange
        let texts = ["Café cafe", "Straße ıi", "École ecole"]

        // Act
        let results = texts.map(tokens)

        // Assert
        #expect(results == [
            ["0:word:cafe", "0:accented:cafe\u{1E}café", "1:word:cafe"],
            ["0:word:strasse", "1:word:ii", "1:accented:ii\u{1E}ıi"],
            ["0:word:ecole", "0:accented:ecole\u{1E}école", "1:word:ecole"],
        ])
    }

    /// M20: Chinese and Japanese runs are indexed by character and adjacent pair, one position per character, across
    /// the system's word cuts (it cuts 全文検索 into 全文 and 検索; the pair 文検 must still be there). Fails if a run is
    /// cut where the system cuts words.
    @Test func m20HanAndKanaByCharacterAndPair() {
        // Arrange
        let text = "全文検索"

        // Act
        let result = tokens(text)

        // Assert
        #expect(result == [
            "0:cjkCharacter:全", "0:cjkPair:全文", "1:cjkCharacter:文", "1:cjkPair:文検", "2:cjkCharacter:検", "2:cjkPair:検索",
            "3:cjkCharacter:索",
        ])
    }

    /// M21: a Latin word between Japanese characters is a word of its own.
    @Test func m21LatinInsideJapaneseIsAWord() {
        // Arrange
        let text = "Slackで検索"

        // Act
        let result = tokens(text)

        // Assert
        #expect(result == [
            "0:word:slack", "1:cjkCharacter:で", "1:cjkPair:で検", "2:cjkCharacter:検", "2:cjkPair:検索", "3:cjkCharacter:索",
        ])
    }

    /// M22: a Korean word keeps its particles; its beginnings from two syllables are parts, so `학교` finds
    /// "학교에서" but not "대학교". Fails if beginnings are missing or inner pieces are indexed.
    @Test func m22KoreanWordBeginningsAreParts() {
        // Arrange
        let texts = ["학교에서", "대학교"]

        // Act
        let results = texts.map(tokens)

        // Assert
        #expect(results == [["0:word:학교에서", "0:part:학교", "0:part:학교에"], ["0:word:대학교", "0:part:대학"]])
    }

    /// M23: Thai is cut into words by the system's dictionary.
    @Test func m23ThaiIsCutIntoWords() {
        // Arrange
        let text = "ภาษาไทยไม่มีช่องว่าง"

        // Act
        let result = tokens(text)

        // Assert
        #expect(result == ["0:word:ภาษาไทย", "1:word:ไม่มี", "2:word:ช่องว่าง"])
    }

    /// M1, M20: the system's splitter sees the text in stretches of `TextSegments.splitterStretch` scalars; a long
    /// text with spaces keeps every word whole where a stretch ends, and a Chinese run longer than a stretch stays one
    /// run, its pairs continuing across the cut. Fails if a stretch ends inside a word with white space after it, or a
    /// run loses its pair at the cut.
    @Test func splitterStretchesKeepWordsAndRunsWhole() {
        // Arrange
        let words = String(repeating: "word ", count: 600)
        let run = String(repeating: "検", count: 1_500)

        // Act
        let wordTokens = analyzer.document(words)
        let runTokens = analyzer.document(run)

        // Assert
        #expect(words.unicodeScalars.count > TextSegments.splitterStretch)
        #expect(wordTokens.count == 600)
        #expect(wordTokens.allSatisfy { $0.mark == .word && $0.text == "word" })
        #expect(runTokens.filter { $0.mark == .cjkPair }.count == 1_499)
        #expect(runTokens.last?.position == 1_499)
    }

    /// S17, for the reader's marks: `wordRanges(of:)` gives one UTF-16 range per dense position, and the text at each
    /// range folds to that position's word or character token, through compounds, numbers, accents, a word that folds
    /// to nothing (a lone combining mark) and a Japanese run. Fails if a range belongs to another position, if the
    /// positions a dropped word left are not dropped from the ranges too, or if a range is counted in other units.
    @Test func wordRangesMatchEveryPositionsToken() {
        // Arrange
        let text = "Search PR-1234, 1,000 caf\u{E9} \u{301} 全文検索のテスト ok"
        let utf16 = Array(text.utf16)

        // Act
        let tokens = analyzer.document(text)
        let ranges = analyzer.wordRanges(of: UserText(text))

        // Assert
        let positions = Int((tokens.last?.position ?? -1) + 1)
        let expected = (0..<positions).map { position in
            tokens.first { $0.position == position && ($0.mark == .word || $0.mark == .cjkCharacter) }?.text ?? ""
        }
        let shown = ranges.map { AnalysisFolding.folded(String(decoding: utf16[$0], as: UTF16.self)[...]) }
        #expect(ranges.count == positions)
        #expect(shown == expected)
    }

    /// The search file refuses a gap in positions (`positionsNotDense`), so a position that made no token is not
    /// counted: positions 0, 2, 2, 5 become 0, 1, 1, 2, marks and texts untouched. Fails if `dense` keeps a gap or
    /// merges two positions.
    @Test func positionsAreRenumberedWithoutGaps() {
        // Arrange
        let tokens = [
            IndexToken(position: 0, mark: .word, text: "a"), IndexToken(position: 2, mark: .word, text: "b"),
            IndexToken(position: 2, mark: .part, text: "b"), IndexToken(position: 5, mark: .word, text: "c"),
        ]

        // Act
        let dense = SearchAnalyzer.dense(tokens)

        // Assert
        #expect(dense.map(\.position) == [0, 1, 1, 2])
        #expect(dense.map(\.text) == ["a", "b", "b", "c"])
        #expect(dense.map(\.mark) == [.word, .word, .part, .word])
    }

    /// A control character never reaches a token, even inside a word a splitter hands over whole (the system's splitter
    /// cuts at them, a future one might not): folding removes it in both spellings. Fails if folding keeps U+001F,
    /// U+001D or U+0000, which the search file refuses or uses as its own separators.
    @Test func foldingRemovesControlCharactersInsideAWord() {
        // Arrange
        let words = ["a\u{1F}b", "x\u{1D}y", "ok\u{0}go", "Caf\u{E9}\u{1F}s"]

        // Act
        let folded = words.map { AnalysisFolding.folded($0[...]) }
        let accented = words.map { AnalysisFolding.accented($0[...]) }

        // Assert
        #expect(folded == ["ab", "xy", "okgo", "cafes"])
        #expect(accented == ["ab", "xy", "okgo", "caf\u{E9}s"])
    }

    /// The revision carries Fabric's rules (3 since base forms and camelCase parts need three letters, 2026-11-18) and the
    /// forms' system build, so stored tokens can be recomputed after a system update. Fails if the build is not passed
    /// through, or the rules changed without their revision.
    @Test func revisionCarriesTheFormsSystemBuild() {
        // Arrange
        let expected = AnalyzerRevision(fabric: 3, systemBuild: "table-1")

        // Act
        let revision = analyzer.revision

        // Assert
        #expect(revision == expected)
    }
}
