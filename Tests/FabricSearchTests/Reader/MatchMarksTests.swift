import FabricCore
import FabricStore
import FabricTestScratchTesting
import Testing

@testable import FabricSearch
@testable import FabricSearchEngine

/// What a card marks (S17; the yardstick's `marksAreWhatMatched`): every word that matched, whole, in UTF-16 units of
/// the record's text, at the grade it matched with; never a word that did not match, never letters inside a word.
@Suite(.scratchDirectory)
struct MatchMarksTests {
    /// For `search`, the word and its form are marked whole, every time they occur, and "research" is not marked.
    /// Mistake caught: only the first occurrence marked, or a form left unmarked.
    @Test func everyMatchedWordIsMarkedWhole() throws {
        // Arrange
        let fixture = try ReaderFixture()
        try fixture.add("search research searches and search", daysAgo: 1)

        // Act
        let page = try fixture.page(Q.words("search"))

        // Assert
        let hit = try #require(page.hits.first)
        #expect(hit.matches == [MatchSpan(range: 0..<6, grade: .folded), MatchSpan(range: 16..<24, grade: .form), MatchSpan(range: 29..<35, grade: .folded)])
    }

    /// A beginning marks the whole word it begins, not the typed letters. Mistake caught: marking "dep" inside
    /// "deployment".
    @Test func aBeginningMarksTheWholeWord() throws {
        // Arrange
        let fixture = try ReaderFixture()
        try fixture.add("the deployment failed", daysAgo: 1)

        // Act
        let page = try fixture.page(Q.all(Q.require(.term("dep", beginning: true))))

        // Assert
        #expect(page.hits.first?.matches == [MatchSpan(range: 4..<14, grade: .beginning)])
    }

    /// A phrase marks each of its words where it matched as the phrase, and a lone occurrence of one of its words
    /// elsewhere is not marked. Mistake caught: a phrase's length ignored, marking only its first word.
    @Test func aPhraseMarksItsWords() throws {
        // Arrange
        let fixture = try ReaderFixture()
        try fixture.add("notes first, then release notes", daysAgo: 1)

        // Act
        let page = try fixture.page(Q.all(Q.require(.phrase("release notes"))))

        // Assert
        #expect(page.hits.first?.matches == [MatchSpan(range: 18..<25, grade: .folded), MatchSpan(range: 26..<31, grade: .folded)])
    }

    /// Ranges are UTF-16 code units: after an emoji (two units) and an accented letter, the marks still sit on the
    /// words. Mistake caught: ranges counted in characters.
    @Test func rangesAreUTF16() throws {
        // Arrange
        let fixture = try ReaderFixture()
        try fixture.add("👍 café budget", daysAgo: 1)

        // Act
        let page = try fixture.page(Q.words("budget"))

        // Assert
        #expect(page.hits.first?.matches == [MatchSpan(range: 8..<14, grade: .folded)])
    }

    /// Under Newest the marks are the same as under Most Relevant. Mistake caught: marks drawn only on the ranked path.
    @Test func everyOrderMarks() throws {
        // Arrange
        let fixture = try ReaderFixture()
        try fixture.add("budget and budgeting", daysAgo: 1)

        // Act
        let relevant = try fixture.page(Q.words("budget"))
        let newest = try fixture.page(Q.words("budget"), sort: .newest)

        // Assert
        #expect(relevant.hits.first?.matches == [MatchSpan(range: 0..<6, grade: .folded), MatchSpan(range: 11..<20, grade: .form)])
        #expect(newest.hits.first?.matches == relevant.hits.first?.matches)
    }

    /// A word matched only through a filter or an exclusion's alternative is not marked: `budget -plan` marks only
    /// "budget". Mistake caught: marks drawn from every phrase, field and exclusion ones included.
    @Test func onlyTextMatchesAreMarked() throws {
        // Arrange
        let fixture = try ReaderFixture()
        try fixture.add("budget review", daysAgo: 1, sender: ReaderFixture.ann)

        // Act
        let page = try fixture.page(
            Q.all(Q.require(.term("budget", beginning: false)), Q.require(.term("plan", beginning: false), excluded: true), Q.require(.sender(ReaderFixture.ann))))

        // Assert
        #expect(page.hits.first?.matches == [MatchSpan(range: 0..<6, grade: .folded)])
    }

    /// Typing an accent the message also has should outrank the folded match even when the term itself has none to
    /// fold ("cafe" typed for "cafe" above "café"). The token scheme cannot tell them apart yet; the analyser
    /// (`search-analyzer`) owns it (the lead's decision 3 of 2026-11-17).
    @Test(.disabled("waiting for search-analyzer: the typed form exactly as written must outrank the folded one"))
    func theTypedFormOutranksTheFoldedOne() throws {
        // Arrange
        let fixture = try ReaderFixture()
        try fixture.add("cafe tonight", daysAgo: 2)
        try fixture.add("café tonight", daysAgo: 1)

        // Act
        let page = try fixture.page(Q.words("cafe"))

        // Assert
        #expect(page.texts == ["cafe tonight", "café tonight"])
    }
}
