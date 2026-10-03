import FabricBench
import Foundation
import Testing

/// `TimingSamples` and `ScenarioReport`: the statistics `scripts/bench.sh` gates on.
struct TimingSamplesTests {
    /// The median of an odd number of samples is the middle one whatever the order they arrived in.
    @Test func medianOfOddSampleCountIsTheMiddleSample() throws {
        // Arrange
        let samples = try TimingSamples([.milliseconds(9), .milliseconds(1), .milliseconds(5)])

        // Act
        let median = samples.median

        // Assert
        #expect(median == 5_000_000)
        #expect(samples.minimum == 1_000_000)
        #expect(samples.maximum == 9_000_000)
        #expect(samples.count == 3)
    }

    /// The median of an even number of samples is the mean of the two middle ones.
    @Test func medianOfEvenSampleCountIsTheMeanOfTheMiddlePair() throws {
        // Arrange
        let samples = try TimingSamples([.nanoseconds(10), .nanoseconds(40), .nanoseconds(20), .nanoseconds(31)])

        // Act
        let median = samples.median

        // Assert
        #expect(median == 25)
    }

    /// Percentiles are nearest-rank: with 100 samples of 1 to 100 ns, p95 is 95 ns and p99 is 99 ns, and a
    /// single sample is every percentile.
    @Test func percentilesUseNearestRank() throws {
        // Arrange
        let hundred = try TimingSamples((1...100).map { Duration.nanoseconds($0) })
        let single = try TimingSamples([.nanoseconds(7)])

        // Act
        let p95 = hundred.percentile(.p95)
        let p99 = hundred.percentile(.p99)
        let singleP99 = single.percentile(.p99)

        // Assert
        #expect(p95 == 95)
        #expect(p99 == 99)
        #expect(singleP99 == 7)
    }

    /// A measurement without samples is refused.
    @Test func emptySamplesAreRefused() {
        // Arrange
        let durations: [Duration] = []

        // Act
        let failure = #expect(throws: TimingSamplesError.self) { try TimingSamples(durations) }

        // Assert
        #expect(failure == .empty)
    }

    /// A report carries the scenario, the run count and every statistic, and its JSON decodes back to an
    /// equal report with the keys the script reads.
    @Test func reportEncodesToJSONThatTheScriptCanRead() throws {
        // Arrange
        let samples = try TimingSamples((1...20).map { Duration.microseconds($0) })
        let report = ScenarioReport(scenario: try ScenarioName("store.fence"), samples: samples)

        // Act
        let data = try report.jsonData()
        let decoded = try JSONDecoder().decode(ScenarioReport.self, from: data)
        let keys = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any]).keys.sorted()

        // Assert
        #expect(decoded == report)
        #expect(report.scenario == "store.fence")
        #expect(report.runs == 20)
        #expect(report.medianNanoseconds == 10_500)
        #expect(report.p95Nanoseconds == 19_000)
        #expect(report.p99Nanoseconds == 20_000)
        #expect(
            keys == [
                "formatVersion", "maxNanoseconds", "medianNanoseconds", "minNanoseconds", "p95Nanoseconds",
                "p99Nanoseconds", "runs", "scenario",
            ])
    }
}
