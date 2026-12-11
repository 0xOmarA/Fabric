import FabricCore
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricSearch
@testable import FabricSearchEngine

/// Counted work of the reader's first page at 10,000 and 100,000 generated messages over three years (spec P2,
/// docs/architecture/20-data-core.md section 17): statement steps, pager page requests and matches scored, for a
/// word in 40% of messages, it with a word in 1%, and the common word from one sender. Each page also equals
/// the best 30 of every match ranked with no bound, so the work saved is never a hit lost.
@Suite(.scratchDirectory)
struct ReaderWorkTests {
    /// The queries measured.
    enum Measured: CaseIterable {
        /// "the", in 40% of messages, Most Relevant.
        case commonRelevant
        /// "the", Newest.
        case commonNewest
        /// "the alpha7": the common word and one in 97 messages.
        case twoWords
        /// "the" from one sender.
        case commonFromOne
        case commonInRoom
        case prefix
        case dateRange
        case combinedFilters
        case combinedNoMatches
        case noMatches

        /// The structured query.
        var query: StructuredQuery {
            switch self {
            case .commonRelevant, .commonNewest: Q.words("the")
            case .twoWords: Q.words("the", "alpha7")
            case .commonFromOne: Q.all(Q.require(.term("the", beginning: false)), Q.require(.sender(TestIDs.user("@u6:fabric.test"))))
            case .commonInRoom: Q.all(Q.require(.term("the", beginning: false)), Q.require(.conversation([TestIDs.room("r0")])))
            case .prefix: Q.all(Q.require(.term("alpha1", beginning: true)))
            case .dateRange: Q.all(Q.require(.term("the", beginning: false)), Q.require(.time(notBefore: ReaderFixture.ago(days: 7), before: nil)))
            case .combinedFilters:
                Q.all(Q.require(.term("the", beginning: false)), Q.require(.conversation([TestIDs.room("r6"), TestIDs.room("r106")])),
                      Q.require(.sender(TestIDs.user("@u6:fabric.test"))), Q.require(.time(notBefore: ReaderFixture.ago(days: 500), before: nil)))
            case .combinedNoMatches:
                Q.all(Q.require(.term("the", beginning: false)), Q.require(.conversation([TestIDs.room("r7")])),
                      Q.require(.sender(TestIDs.user("@u6:fabric.test"))))
            case .noMatches: Q.words("xyzzyneverappears")
            }
        }

        /// The sort.
        var sort: SearchSort { self == .commonNewest ? .newest : .relevance }
    }

    /// This person is `@u0`, uses twenty conversations and knows forty-nine people.
    static let use = UseFacts(
        me: TestIDs.user("@u0:fabric.test"), usedConversations: Set((0..<20).map { TestIDs.room("r\($0)") }),
        people: Set((1..<50).map { TestIDs.user("@u\($0):fabric.test") }))

    /// Three years in milliseconds.
    static let threeYears: Int64 = 3 * 365 * ReaderFixture.day

    /// The work of every measured first page at 10,000 and at 100,000 messages. The figures are printed for the
    /// hand-in; the assertions are what the bound promises: the page is exact, Newest reads one page of rows, and
    /// Most Relevant scores far fewer matches than there are.
    @Test func firstPageWorkAtTenAndHundredThousand() throws {
        // Arrange
        let small = try PlainSearchFile(named: "small")
        try small.fill(count: 10_000, newest: ReaderFixture.now, spacing: Self.threeYears / 10_000)
        let large = try PlainSearchFile(named: "large")
        try large.fill(count: 100_000, newest: ReaderFixture.now, spacing: Self.threeYears / 100_000)

        // Act
        let atSmall = try Self.measure(small)
        let atLarge = try Self.measure(large)

        // Assert
        for measured in Measured.allCases {
            let ten = try #require(atSmall[measured])
            let hundred = try #require(atLarge[measured])
            print(
                "reader work \(measured): 10k steps \(ten.page.work.statementSteps) pages \(ten.page.work.pageRequests) scored \(ten.page.work.matchesScored) of \(ten.matches); 100k steps \(hundred.page.work.statementSteps) pages \(hundred.page.work.pageRequests) scored \(hundred.page.work.matchesScored) of \(hundred.matches)"
            )
            #expect(ten.page.keys == ten.best, "\(measured)")
            #expect(hundred.page.keys == hundred.best, "\(measured)")
        }
        let countsAtSmall = try Self.counts(small)
        let countsAtLarge = try Self.counts(large)
        print(
            "reader counts the: 10k steps \(countsAtSmall.work.statementSteps) pages \(countsAtSmall.work.pageRequests); 100k steps \(countsAtLarge.work.statementSteps) pages \(countsAtLarge.work.pageRequests)"
        )
        #expect(countsAtSmall.counts.values.reduce(0, +) == 2 * 4_000)
        #expect(countsAtLarge.counts.values.reduce(0, +) == 2 * 40_000)
        let newest = try #require(atLarge[.commonNewest])
        #expect(newest.page.work.matchesScored == 31)
        let common = try #require(atLarge[.commonRelevant])
        #expect(common.page.work.matchesScored * 4 < common.matches)
    }

    @Test func denseRecentMatchesWithoutBonusesSkipTheOlderRankingWork() throws {
        // Arrange
        let file = try PlainSearchFile(named: "dense")
        try file.fill(count: 100_000, newest: ReaderFixture.now, spacing: 100, withReactions: false)
        let reader = BoundReader(store: file, authority: StoreAgrees(), clock: StillClock(now: ReaderFixture.now), words: StandInAnalyzer())
        let builder = EngineQueryBuilder(analyzer: StandInAnalyzer(), with: FixedWith())
        let query = Q.words("the")
        let use = UseFacts(me: TestIDs.user("@absent:fabric.test"), usedConversations: [], people: [])
        let engine = try builder.query(query, sort: .relevance, scope: .account)
        let plan = try #require(MatchPlan(engine))

        // Act
        let matched = try file.count(MatchProbe(plan: plan, lowest: SearchDocKey(rawValue: 0), highest: SearchDocKey(rawValue: .max),
                                                newestFirst: true, limit: 100_000))
        let ranked = try reader.page(EngineRequest(query: engine, cursor: nil, pageSize: 30), use: use)
        let newest = try reader.page(EngineRequest(query: builder.query(query, sort: .newest, scope: .account), cursor: nil, pageSize: 30), use: use)

        // Assert
        print("reader work dense recent: scored \(ranked.work.matchesScored) of \(matched) matches")
        #expect(matched == 40_000)
        #expect(ranked.keys == newest.keys)
        #expect(ranked.work.matchesScored <= 128)
        #expect(ranked.ranked == .everyMatch)
    }

    /// The counts of "the" on `file`.
    static func counts(_ file: PlainSearchFile) throws -> SearchCounts {
        let builder = EngineQueryBuilder(analyzer: StandInAnalyzer(), with: FixedWith())
        let reader = BoundReader(store: file, authority: StoreAgrees(), clock: StillClock(now: ReaderFixture.now), words: StandInAnalyzer())
        return try reader.counts(try builder.query(Q.words("the"), sort: .relevance, scope: .account))
    }

    /// One measured page, how many messages match, and the keys of the best page by brute force.
    struct Measurement {
        let page: RankedPage
        let matches: Int
        let best: [SearchDocKey]
    }

    /// Every measured query's first page on `file`, and its brute-force answer.
    static func measure(_ file: PlainSearchFile) throws -> [Measured: Measurement] {
        let builder = EngineQueryBuilder(analyzer: StandInAnalyzer(), with: FixedWith())
        let reader = BoundReader(store: file, authority: StoreAgrees(), clock: StillClock(now: ReaderFixture.now), words: StandInAnalyzer())
        var results: [Measured: Measurement] = [:]
        for measured in Measured.allCases {
            let query = try builder.query(measured.query, sort: measured.sort, scope: .account)
            let page = try reader.page(EngineRequest(query: query, cursor: nil, pageSize: 30), use: use)
            let plan = try #require(MatchPlan(query))
            let every = try file.matches(
                MatchProbe(plan: plan, lowest: query.keys?.lower ?? SearchDocKey(rawValue: 0), highest: query.keys?.upper ?? SearchDocKey(rawValue: .max),
                           newestFirst: true, limit: 1_000_000)).rows
            let best: [SearchDocKey]
            if measured.sort == .newest {
                best = Array(every.prefix(30).map(\.key))
            } else {
                let ranking = RelevanceRanking(plan: plan, use: use, rankedAt: ReaderFixture.now)
                best = every.map { (score: ranking.score($0), whole: ranking.isWhole($0), key: $0.key) }
                    .sorted(by: ReaderFixture.ranksBefore).prefix(30).map(\.key)
            }
            results[measured] = Measurement(page: page, matches: every.count, best: best)
        }
        return results
    }
}
