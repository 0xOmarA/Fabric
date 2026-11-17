import FabricCore
import FabricStore
import FabricTestScratchTesting
import Testing

@testable import FabricSearch
@testable import FabricSearchEngine

/// Counts per conversation and per person for the results page's filters (P3): over every match of the query, with
/// its filters, exclusions and dates; and what is not built yet refuses by name.
@Suite(.scratchDirectory)
struct SearchCountsTests {
    /// Every match counts once under its conversation and once under its sender; a non-match, an excluded message
    /// and one outside the dates do not. Mistake caught: counts of the first page only, or of a query without its
    /// exclusions or dates.
    @Test func countsAreOfEveryMatchOfTheWholeQuery() throws {
        // Arrange
        let fixture = try ReaderFixture()
        try fixture.file.transaction {
            for index in 0..<40 {
                try fixture.add("budget \(index)", daysAgo: Double(index) * 0.1, room: index < 25 ? ReaderFixture.daily : ReaderFixture.quiet,
                    sender: index.isMultiple(of: 2) ? ReaderFixture.ann : ReaderFixture.bob)
            }
            try fixture.add("budget draft", daysAgo: 1, room: ReaderFixture.daily, sender: ReaderFixture.ann)
            try fixture.add("budget old", daysAgo: 30, room: ReaderFixture.other, sender: ReaderFixture.cat)
            try fixture.add("plan only", daysAgo: 1, room: ReaderFixture.other, sender: ReaderFixture.cat)
        }
        let query = try fixture.engine(
            Q.all(
                Q.require(.term("budget", beginning: false)), Q.require(.term("draft", beginning: false), excluded: true),
                Q.require(.time(notBefore: ReaderFixture.ago(days: 10), before: nil))))
        let reader = SearchFileReader(store: fixture.file, authority: StoreAgrees(), clock: StillClock(now: ReaderFixture.now), words: StandInAnalyzer())

        // Act
        let counts = try reader.counts(query)

        // Assert
        #expect(
            counts.counts == [
                .conversation(ReaderFixture.daily): 25, .conversation(ReaderFixture.quiet): 15, .sender(ReaderFixture.ann): 20,
                .sender(ReaderFixture.bob): 20,
            ])
        #expect(counts.work.statementSteps > 0)
    }

    /// The total counts every match up to the cap and says whether it stopped there: 40 matches are exactly 40
    /// under a cap of 50, and "at least 30" under a cap of 30. Mistake caught: a capped count reported as exact, or
    /// the cap's extra row counted.
    @Test func theTotalSaysWhetherTheCapCutIt() throws {
        // Arrange
        let fixture = try ReaderFixture()
        try fixture.file.transaction {
            for index in 0..<40 {
                try fixture.add("budget \(index)", daysAgo: Double(index) * 0.1)
            }
            try fixture.add("plan only", daysAgo: 1)
        }
        let query = try fixture.engine(Q.words("budget"))
        let reader = SearchFileReader(store: fixture.file, authority: StoreAgrees(), clock: StillClock(now: ReaderFixture.now), words: StandInAnalyzer())

        // Act
        let under = try reader.total(query, upTo: 50)
        let over = try reader.total(query, upTo: 30)

        // Assert
        #expect(under.count == 40 && under.exact)
        #expect(over.count == 30 && !over.exact)
    }

    /// Corrections are another branch's: until they land the reader refuses by name instead of answering an empty
    /// list that reads as "no corrections". Mistake caught: an empty answer.
    @Test func correctionsRefuseByName() throws {
        // Arrange
        let fixture = try ReaderFixture()
        let reader = SearchFileReader(store: fixture.file, authority: StoreAgrees(), clock: StillClock(now: ReaderFixture.now), words: StandInAnalyzer())

        // Act
        let result = Result { () throws(SearchReaderFailure) in try reader.corrections(of: UserText("bugdet")) }

        // Assert
        #expect(throws: SearchReaderFailure.notBuilt(.corrections)) { try result.get() }
    }
}
