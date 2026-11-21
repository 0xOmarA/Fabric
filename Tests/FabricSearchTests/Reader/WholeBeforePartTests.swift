import FabricCore
import FabricStore
import FabricTestScratchTesting
import Testing

@testable import FabricSearch
@testable import FabricSearchEngine

/// Most Relevant: a message holding the typed word whole ranks before one holding it only as a part of a longer word,
/// whatever their ages; age weighs inside each group (the lead's decision, 2026-11-19; R4). Runs the real analyser,
/// which marks the words of a compound as its parts.
@Suite(.scratchDirectory)
struct WholeBeforePartTests {
    /// The analyser, with no word forms.
    private static let analyzer = SearchAnalyzer(forms: TableWordForms(table: [:]))

    /// A whole word written a year ago comes first, before two parts of compounds written this week, which follow
    /// newest first; with a page of one, the walk still reaches the old whole word past the recent parts. Mistakes
    /// caught: the score alone deciding (the recent part first), and the walk stopping at the recent parts before it
    /// reached the old whole word.
    @Test func anOldWholeWordRanksBeforeRecentParts() throws {
        // Arrange
        let fixture = try ReaderFixture(analyzer: Self.analyzer)
        try fixture.add("run deploy_script now", daysAgo: 1)
        try fixture.add("the pre-deploy check", daysAgo: 2)
        try fixture.add("we deploy on fridays", daysAgo: 365)
        try fixture.add("nothing to see", daysAgo: 3)

        // Act
        let whole = try fixture.page(Q.words("deploy"))
        let first = try fixture.page(Q.words("deploy"), pageSize: 1)

        // Assert
        #expect(whole.texts == ["we deploy on fridays", "run deploy_script now", "the pre-deploy check"])
        #expect(first.texts == ["we deploy on fridays"])
    }

    /// A literal part gets R4's better grade when the competing match is an inflected word.
    @Test func aLiteralPartRanksBeforeAnInflection() throws {
        // Arrange
        let analyzer = SearchAnalyzer(forms: TableWordForms(table: ["mangos": "mango"]))
        let fixture = try ReaderFixture(analyzer: analyzer)
        try fixture.add("mangos flag is on", daysAgo: 1)
        try fixture.add("mango_flag is on", daysAgo: 1)

        // Act
        let page = try fixture.page(Q.words("mango"))

        // Assert
        #expect(page.texts == ["mango_flag is on", "mangos flag is on"])
    }
}
