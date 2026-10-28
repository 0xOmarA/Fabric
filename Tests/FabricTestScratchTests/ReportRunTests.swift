import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// `ReportFigure` and `ReportRun.write`: the figures the `*ReportTests` suites hand to `scripts/bench.sh --report`.
@Suite(.scratchDirectory)
struct ReportRunTests {
    /// Durations become whole nanoseconds with the median of an even count as the mean of the middle pair and
    /// nearest-rank percentiles, the statistics FabricBench's reports carry.
    @Test func durationFigureCarriesNearestRankStatisticsInNanoseconds() throws {
        // Arrange
        let durations = (1...20).reversed().map { Duration.microseconds($0) }

        // Act
        let figure = try ReportFigure(scenario: "call.setup", durations: durations, target: FigureTarget(.p95, limit: 1_500_000_000))

        // Assert
        #expect(figure.unit == .nanoseconds)
        #expect(figure.runs == 20)
        #expect(figure.minimum == 1_000)
        #expect(figure.median == 10_500)
        #expect(figure.p95 == 19_000)
        #expect(figure.p99 == 20_000)
        #expect(figure.maximum == 20_000)
        #expect(figure.budget == FigureTarget(.p95, limit: 1_500_000_000))
    }

    /// A figure is written as `<scenario>.json` under the keys `scripts/bench.sh` reads, in figure format 3, and a
    /// figure without a target writes no `budget` key.
    @Test func figureIsWrittenUnderTheScriptsKeys() throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "report").appending(path: "figures", directoryHint: .isDirectory)
        let figure = try ReportFigure(scenario: "agent.footprint", unit: .bytes, samples: [30, 10, 20])

        // Act
        try ReportRun.write(figure, into: folder)
        let data = try Data(contentsOf: folder.appending(path: "agent.footprint.json"))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])

        // Assert
        #expect(object.keys.sorted() == ["formatVersion", "maximum", "median", "minimum", "p95", "p99", "runs", "scenario", "unit"])
        #expect(object["formatVersion"] as? Int == 3)
        #expect(object["unit"] as? String == "bytes")
        #expect(object["median"] as? Int64 == 20)
        #expect(try JSONDecoder().decode(ReportFigure.self, from: data) == figure)
    }

    /// A figure needs at least one sample.
    @Test func figureWithoutSamplesIsRefused() {
        // Arrange
        let samples: [Int64] = []

        // Act
        let failure = #expect(throws: ReportRunFailure.self) {
            try ReportFigure(scenario: "agent.idleCpu", unit: .partsPerMillion, samples: samples)
        }

        // Assert
        #expect(failure == .noSamples("agent.idleCpu"))
    }
}
