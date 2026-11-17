import FabricCore
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricSearch
@testable import FabricSearchEngine

/// The ranking limit (spec O9, the lead's decision of 2026-11-17): Most Relevant ranks at most the newest
/// `rankingLimit` matches, and a page cut by it says so. Here the limit is 40; the app's is 200,000.
@Suite(.scratchDirectory)
struct RankingLimitTests {
    /// A hundred matches: ninety-nine weak ones about a hundred days old, and the best one, three years old.
    private static func corpus() throws -> ReaderFixture {
        let fixture = try ReaderFixture()
        try fixture.file.transaction {
            try fixture.add("budget kept", daysAgo: 1_100, room: ReaderFixture.daily, sender: ReaderFixture.ann, kinds: [.pin])
            for index in 0..<99 {
                try fixture.add("budgeting \(index)", daysAgo: 100 + Double(index) * 0.1)
            }
        }
        return fixture
    }

    /// The best of all matches, by scoring every one.
    private static func fullRanking(_ fixture: ReaderFixture) throws -> [SearchDocKey] {
        let plan = try #require(MatchPlan(try fixture.engine(Q.words("budget"))))
        let ranking = RelevanceRanking(plan: plan, use: ReaderFixture.someUse, rankedAt: ReaderFixture.now)
        let every = try fixture.file.matches(
            MatchProbe(plan: plan, lowest: SearchDocKey(rawValue: 0), highest: SearchDocKey(rawValue: .max), newestFirst: true, limit: 1_000)).rows
        return every.map { (score: ranking.score($0), key: $0.key) }.sorted { $0.score != $1.score ? $0.score > $1.score : $0.key > $1.key }.map(\.key)
    }

    /// Under the limit the page is the full ranking and says every match was ranked. Mistake caught: a limit that
    /// cuts or reports when it was not reached.
    @Test func underTheLimitThePageIsTheFullRanking() throws {
        // Arrange
        let fixture = try Self.corpus()
        let full = try Self.fullRanking(fixture)

        // Act
        let page = try fixture.page(Q.words("budget"), pageSize: 5, use: ReaderFixture.someUse, rankingLimit: 100)

        // Assert
        #expect(page.keys == Array(full.prefix(5)))
        #expect(page.texts.first == "budget kept")
        #expect(page.ranked == .everyMatch)
    }

    /// Over the limit the page is the best of the newest 40 matches, scored exactly 40, and says it was ranked among
    /// the newest 40, so the three-year-old best match is not on it. Mistake caught: the limit not stated, or one off.
    @Test func overTheLimitThePageSaysSoAndRanksTheNewest() throws {
        // Arrange
        let fixture = try Self.corpus()
        let newestForty = try fixture.page(Q.words("budget"), sort: .newest, pageSize: 40).keys
        let full = try Self.fullRanking(fixture).filter(Set(newestForty).contains)

        // Act
        let page = try fixture.page(Q.words("budget"), pageSize: 5, use: ReaderFixture.someUse, rankingLimit: 40)

        // Assert
        #expect(page.ranked == .newest(40))
        #expect(page.keys == Array(full.prefix(5)))
        #expect(!page.texts.contains("budget kept"))
        #expect(page.work.matchesScored == 40)
        #expect(page.next != nil)
    }
}
