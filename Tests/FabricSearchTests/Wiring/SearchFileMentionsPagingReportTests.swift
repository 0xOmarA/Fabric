import FabricCore
import FabricSearch
import FabricTestScratchTesting
import Testing

/// Page timings for 5,000 retained highlight IDs spread through 100,000 searchable messages, using the sealed file
/// and the normal authority checks.
@Suite(.scratchDirectory, .serialized, .reportRun)
struct SearchFileMentionsPagingReportTests {
    /// Measures every page in all three orders and verifies that each order returns the complete ledger.
    @Test func sealedFileMentionsPagingReport() async throws {
        // Arrange
        let file = try await SearchFileMentionsTests.open()
        try await SearchFileMentionsTests.seedLedger(in: file, stride: 20, firstTime: 20, kept: true)
        try SearchFileMentionsTests.seedSearchFile(file, documents: 100_000)
        let pager = SearchFileMentionsTests.pager(file)
        let expected = (1...5_000).map { SearchFileMentionsTests.fixtureID($0 * 20) }

        // Act
        let newest = try await Self.walk(pager, sort: .newest)
        let oldest = try await Self.walk(pager, sort: .oldest)
        let relevant = try await Self.walk(pager, sort: .relevance)

        // Assert
        #expect(newest.events == Array(expected.reversed()))
        #expect(oldest.events == expected)
        #expect(relevant.events == Array(expected.reversed()))
        for (order, durations) in [("newest", newest.durations), ("oldest", oldest.durations), ("relevance", relevant.durations)] {
            try ReportRun.record(try ReportFigure(scenario: "search.mentions.\(order)", durations: durations))
        }
        await file.close()
    }

    /// Times the page call alone while the ordinary paging fixture collects the returned IDs.
    private static func walk(_ pager: any MessageSearchPaging, sort: SearchSort) async throws -> (events: [EventId], durations: [Duration]) {
        var durations: [Duration] = []
        let events = try await SearchFileMentionsTests.walk(sort: sort) { request in
            let start = ContinuousClock.now
            let answer = try await SearchFileMentionsTests.page(pager, request: request)
            durations.append(start.duration(to: .now))
            return answer
        }
        return (events, durations)
    }
}
