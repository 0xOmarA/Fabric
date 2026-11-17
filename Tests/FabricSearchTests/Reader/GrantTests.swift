import FabricCore
import FabricStore
import FabricTestScratchTesting
import Testing

@testable import FabricSearch
@testable import FabricSearchEngine

/// A program's grant (the seam's `visible`, the lead's decision of 2026-11-17): no hit, count or total of a hidden
/// conversation leaves the reader, whether the grant is written into the index query (small) or applied to each match
/// the walk reads (large).
@Suite(.scratchDirectory)
struct GrantTests {
    /// Budget messages in three conversations, the newest in the hidden one.
    private static func corpus() throws -> ReaderFixture {
        let fixture = try ReaderFixture()
        try fixture.add("budget hidden", daysAgo: 1, room: ReaderFixture.other)
        try fixture.add("budget daily", daysAgo: 2, room: ReaderFixture.daily)
        try fixture.add("budget quiet", daysAgo: 3, room: ReaderFixture.quiet)
        try fixture.add("budget hidden again", daysAgo: 4, room: ReaderFixture.other)
        return fixture
    }

    /// The grant's conversations and, for a large grant, two hundred more that hold nothing.
    private static func grant(large: Bool) -> Set<RoomId> {
        let filler = large ? (0..<EngineQueryBuilder.largestIndexedGrant).map { TestIDs.room("empty\($0)") } : []
        return Set([ReaderFixture.daily, ReaderFixture.quiet] + filler)
    }

    /// Under a small grant and a large one alike, every sort's page, the counts and the total hold only the visible
    /// conversations. Mistake caught: a large grant applied to the page but not the walk's ranking, or not to the
    /// counts or the total.
    @Test(arguments: [false, true])
    func nothingOfAHiddenConversationLeaves(large: Bool) throws {
        // Arrange
        let fixture = try Self.corpus()
        let visible = Self.grant(large: large)
        let builder = EngineQueryBuilder(analyzer: StandInAnalyzer(), with: FixedWith())
        let relevant = try builder.query(Q.words("budget"), sort: .relevance, scope: .account, visible: visible)
        let newest = try builder.query(Q.words("budget"), sort: .newest, scope: .account, visible: visible)
        let reader = SearchFileReader(store: fixture.file, authority: StoreAgrees(), clock: StillClock(now: ReaderFixture.now), words: StandInAnalyzer())

        // Act
        let relevantPage = try reader.page(EngineRequest(query: relevant, cursor: nil, pageSize: 30), use: ReaderFixture.noUse)
        let newestPage = try reader.page(EngineRequest(query: newest, cursor: nil, pageSize: 30), use: ReaderFixture.noUse)
        let counts = try reader.counts(relevant)
        let total = try reader.total(relevant, upTo: 1_000)

        // Assert
        #expect((relevant.visible != nil) == large)
        #expect(relevantPage.texts == ["budget daily", "budget quiet"])
        #expect(newestPage.texts == ["budget daily", "budget quiet"])
        #expect(counts.counts[.conversation(ReaderFixture.other)] == nil)
        #expect(counts.counts[.conversation(ReaderFixture.daily)] == 1)
        #expect(counts.counts[.sender(ReaderFixture.bob)] == 2)
        #expect(total.count == 2 && total.exact)
    }
}
