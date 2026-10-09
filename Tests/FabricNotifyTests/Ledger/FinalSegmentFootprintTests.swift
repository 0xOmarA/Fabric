import FabricTestScratchTesting
import Foundation
import Testing

/// The final segment's ranking holds views, not evaluated events (PN 1.7.5; backbone 9.1; BB-A22): the whole
/// response is ranked at once, but each pending candidate is evaluated, kept as its small ranking view and dropped,
/// and only the granted candidates are evaluated again for their presents. Measured in an exit-test child, because
/// the other suites of the target share this process.
@Suite(.serialized, .scratchDirectory)
struct FinalSegmentFootprintTests {
    /// 3,000 pending candidates with 8 KB bodies ranked by one final segment: 20 are presented individually, the other
    /// 2,980 are summarised in 150 summaries, none stays pending, and the final segment raises the child's footprint
    /// high-water mark by less than 16 MB (about 3.5 MB measured), where keeping every candidate's evaluation and event
    /// until the ranking was written raised it by about 75 MB (BB-A22's agent peaked at 58 to 68 MB against its 40 MB
    /// budget). Weaker oracle: the system `footprint` tool's `phys_footprint_peak`.
    @Test(.timeLimit(.minutes(10)))
    func finalSegmentRankingHoldsViewsNotEvaluatedEvents() async throws {
        // Arrange
        let workload = RankingWorkload.evaluated

        // Act
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) {
            let report = try await RankingWorkload.evaluated.run()
            print(RankingWorkload.reportMarker + String(decoding: try JSONEncoder().encode(report), as: UTF8.self))
        }
        let report = try Self.report(in: result)

        // Assert
        #expect(report.individual == 20)
        #expect(report.summaries == workload.rooms)
        #expect(report.summarised == workload.candidates - 20)
        #expect(report.pending == 0)
        #expect(report.growth < 16_000_000, "footprint high-water mark rose by \(report.growth) bytes")
    }

    /// BB-A22's 30,000 pending candidates in 1,500 rooms ranked by one final segment: 20 are presented individually,
    /// the other 29,980 are summarised in 1,500 summaries, none stays pending, and the final segment raises the
    /// child's footprint high-water mark by less than 12 MB (about 7 MB measured, most of it the transaction's
    /// writes to 30,000 candidate rows and 1,500 summaries), because each room keeps only the candidates that may
    /// still take an individual slot and summarises the rest as it is read. Ranking a view of every candidate at
    /// once, grouped by room, sorted and turned into a grant each, raised it by about 24 MB.
    @Test(.timeLimit(.minutes(20)))
    func finalSegmentRankingKeepsOnlyCandidatesThatMayTakeASlot() async throws {
        // Arrange
        let workload = RankingWorkload.wide

        // Act
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) {
            let report = try await RankingWorkload.wide.run()
            print(RankingWorkload.reportMarker + String(decoding: try JSONEncoder().encode(report), as: UTF8.self))
        }
        let report = try Self.report(in: result)

        // Assert
        #expect(report.individual == 20)
        #expect(report.summaries == workload.rooms)
        #expect(report.summarised == workload.candidates - 20)
        #expect(report.pending == 0)
        #expect(report.growth < 12_000_000, "footprint high-water mark rose by \(report.growth) bytes")
    }

    /// The report the child printed.
    private static func report(in result: ExitTest.Result?) throws -> RankingFootprintReport {
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        let line = try #require(output.split(separator: "\n").first { $0.hasPrefix(RankingWorkload.reportMarker) })
        return try JSONDecoder().decode(RankingFootprintReport.self, from: Data(line.dropFirst(RankingWorkload.reportMarker.count).utf8))
    }
}
