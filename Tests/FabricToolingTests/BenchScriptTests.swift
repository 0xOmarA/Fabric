import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/bench.sh`: the 10% regression gate over FabricBench reports (BB 9.1 Law 22, ES 1.10).
@Suite(.scratchDirectory)
struct BenchScriptTests {
    /// A median 12% above the baseline fails the gate with status 1 and names the scenario as a regression,
    /// where a median 8% above passes.
    @Test func benchCompareFailsOnTenPercentRegression() throws {
        // Arrange
        let slow = try BenchFixture(baseline: ["store.fence": 1_000_000])
        try slow.writeRuns(of: "store.fence", medians: [1_120_000, 1_110_000, 1_130_000, 1_150_000, 1_100_001])
        let near = try BenchFixture(baseline: ["store.fence": 1_000_000])
        try near.writeRuns(of: "store.fence", medians: [1_080_000, 1_070_000, 1_090_000, 1_100_000, 1_060_000])

        // Act
        let regression = try slow.compare()
        let withinTolerance = try near.compare()

        // Assert
        #expect(regression.status == 1)
        #expect(
            regression.standardOutput.contains("store.fence\tbaseline 1000000 ns\tmeasured 1120000 ns\t12%\tREGRESSION")
        )
        #expect(regression.standardError.contains("gate failed"))
        #expect(withinTolerance.status == 0)
        #expect(
            withinTolerance.standardOutput.contains("store.fence\tbaseline 1000000 ns\tmeasured 1080000 ns\t8%\tok"))
    }

    /// Exactly 10% above the baseline is within the tolerance, because the gate fails on more than 10%.
    @Test func benchCompareAcceptsExactlyTheTolerance() throws {
        // Arrange
        let fixture = try BenchFixture(baseline: ["sync.commit": 40_000_000])
        try fixture.writeRuns(of: "sync.commit", medians: [44_000_000, 44_000_000, 44_000_000])

        // Act
        let result = try fixture.compare()

        // Assert
        #expect(result.status == 0)
        #expect(result.standardOutput.contains("sync.commit\tbaseline 40000000 ns\tmeasured 44000000 ns\t10%\tok"))
    }

    /// One slow outlier among five runs does not move the median of the runs' medians, and an improvement
    /// passes.
    @Test func benchCompareUsesTheMedianOfRunsAndAcceptsImprovements() throws {
        // Arrange
        let fixture = try BenchFixture(baseline: ["search.firstPage": 2_000_000, "job.chunk": 5_000_000])
        try fixture.writeRuns(of: "search.firstPage", medians: [2_000_000, 9_000_000, 2_010_000, 1_990_000, 2_020_000])
        try fixture.writeRuns(of: "job.chunk", medians: [3_000_000, 3_000_000, 3_000_000, 3_000_000, 3_000_000])

        // Act
        let result = try fixture.compare()

        // Assert
        #expect(result.status == 0)
        #expect(result.standardOutput.contains("search.firstPage\tbaseline 2000000 ns\tmeasured 2010000 ns\t0.5%\tok"))
        #expect(result.standardOutput.contains("job.chunk\tbaseline 5000000 ns\tmeasured 3000000 ns\t-40%\tok"))
    }

    /// A measured scenario without a baseline entry fails the gate instead of passing unchecked.
    @Test func benchCompareFailsForAScenarioWithoutABaseline() throws {
        // Arrange
        let fixture = try BenchFixture(baseline: ["store.fence": 1_000_000])
        try fixture.writeRuns(of: "store.fence", medians: [1_000_000])
        try fixture.writeRuns(of: "store.newScenario", medians: [7_000])

        // Act
        let result = try fixture.compare()

        // Assert
        #expect(result.status == 1)
        #expect(
            result.standardOutput.contains("store.newScenario\tbaseline none ns\tmeasured 7000 ns\tn/a%\tno baseline"))
        #expect(result.standardOutput.contains("store.fence\tbaseline 1000000 ns\tmeasured 1000000 ns\t0%\tok"))
    }

    /// Without a baseline file the gate fails and tells the owner how to record one.
    @Test func benchCompareFailsWhenTheBaselineFileIsMissing() throws {
        // Arrange
        let fixture = try BenchFixture(baseline: nil)
        try fixture.writeRuns(of: "store.fence", medians: [1_000_000])

        // Act
        let result = try fixture.compare()

        // Assert
        #expect(result.status == 1)
        #expect(
            result.standardError.contains(
                "no baseline at \(fixture.baselineURL.path()); record one with scripts/bench.sh --record"))
    }

    /// Recording writes the measured medians next to the scenarios already in the baseline, so measuring one
    /// scenario never drops the others.
    @Test func benchRecordMergesMeasuredMediansIntoTheBaseline() throws {
        // Arrange
        let fixture = try BenchFixture(baseline: ["store.fence": 1_000_000, "job.chunk": 5_000_000])
        try fixture.writeRuns(of: "job.chunk", medians: [4_000_000, 4_200_000, 4_100_000])

        // Act
        let result = try fixture.record()
        let recorded = try fixture.recordedMedians()

        // Assert
        #expect(result.status == 0)
        #expect(recorded == ["store.fence": 1_000_000, "job.chunk": 4_100_000])
    }

    /// A report in a format the script does not know is refused with the internal-failure status rather than
    /// skipped.
    @Test func benchCompareRefusesAReportOfAnUnknownFormat() throws {
        // Arrange
        let fixture = try BenchFixture(baseline: ["store.fence": 1_000_000])
        try fixture.writeRaw(
            #"{"formatVersion": 3, "scenario": "store.fence", "medianNanoseconds": 1}"#, named: "future.json")

        // Act
        let result = try fixture.compare()

        // Assert
        #expect(result.status == 70)
        #expect(result.standardError.contains("cannot read the reports"))
    }

    /// A gating scenario over its budget fails even when its median is within 10% of a baseline that was
    /// recorded while it was already over budget.
    @Test func benchCompareFailsAGatingScenarioOverItsLimitWithinTenPercentOfTheBaseline() throws {
        // Arrange
        let fixture = try BenchFixture(baseline: ["store.fence": 6_000])
        try fixture.writeRuns(
            of: "store.fence", medians: [6_100, 6_100, 6_100], budget: .init(.median, limit: 5_000))

        // Act
        let result = try fixture.compare()

        // Assert
        #expect(result.status == 1)
        #expect(result.standardOutput.contains("store.fence\tbaseline 6000 ns\tmeasured 6100 ns\t1.7%\tok"))
        #expect(result.standardOutput.contains("store.fence\tbudget median 5000 ns\tmeasured 6100 ns\tOVER BUDGET"))
        #expect(result.standardError.contains("exceeds its budget"))
    }

    /// A gating scenario within its budget and baseline passes and shows its budget line, with the budget
    /// read from the declared statistic and not from the median.
    @Test func benchCompareHoldsTheDeclaredStatisticToTheLimit() throws {
        // Arrange
        let fixture = try BenchFixture(baseline: ["app.sendEcho": 8_000_000])
        try fixture.writeRuns(
            of: "app.sendEcho", medians: [8_000_000, 8_000_000, 8_000_000], p95s: [15_000_000, 14_000_000, 16_000_000],
            budget: .init(.p95, limit: 16_000_000))

        // Act
        let result = try fixture.compare()

        // Assert
        #expect(result.status == 0)
        #expect(
            result.standardOutput.contains(
                "app.sendEcho\tbudget p95 16000000 ns\tmeasured 15000000 ns\twithin budget"))
    }

    /// A reporting scenario that misses its budget and regresses against its baseline is printed as a
    /// reported miss and the gate still passes.
    @Test func benchCompareOnlyReportsAReportingScenarioOverItsLimit() throws {
        // Arrange
        let fixture = try BenchFixture(baseline: ["app.firstSyncLargeAccount": 5_000_000_000])
        try fixture.writeRuns(
            of: "app.firstSyncLargeAccount", medians: [9_000_000_000, 9_000_000_000, 9_000_000_000],
            p95s: [12_000_000_000, 12_000_000_000, 12_000_000_000], gateClass: .reporting,
            budget: .init(.p95, limit: 10_000_000_000))

        // Act
        let result = try fixture.compare()

        // Assert
        #expect(result.status == 0)
        #expect(
            result.standardOutput.contains(
                "app.firstSyncLargeAccount\tbaseline 5000000000 ns\tmeasured 9000000000 ns\t80%\tREGRESSION (reported)"
            ))
        #expect(
            result.standardOutput.contains(
                "app.firstSyncLargeAccount\tbudget p95 10000000000 ns\tmeasured 12000000000 ns\tOVER BUDGET (reported)"
            ))
    }

    /// A reporting scenario with no baseline entry is reported, not failed.
    @Test func benchCompareOnlyReportsAReportingScenarioWithoutABaseline() throws {
        // Arrange
        let fixture = try BenchFixture(baseline: ["store.fence": 1_000_000])
        try fixture.writeRuns(of: "store.fence", medians: [1_000_000])
        try fixture.writeRuns(
            of: "system.wakeToLiveLargeAccount", medians: [40_000_000_000], gateClass: .reporting,
            budget: .init(.median, limit: 30_000_000_000))

        // Act
        let result = try fixture.compare()

        // Assert
        #expect(result.status == 0)
        #expect(
            result.standardOutput.contains(
                "system.wakeToLiveLargeAccount\tbaseline none ns\tmeasured 40000000000 ns\tn/a%\tno baseline (reported)"
            ))
    }

    /// Recording refuses to write a baseline while a gating scenario is over its budget.
    @Test func benchRecordFailsAGatingScenarioOverItsLimitAndWritesNothing() throws {
        // Arrange
        let fixture = try BenchFixture(baseline: ["store.fence": 4_000])
        try fixture.writeRuns(
            of: "store.fence", medians: [7_000, 7_000, 7_000], budget: .init(.median, limit: 5_000))

        // Act
        let result = try fixture.record()
        let recorded = try fixture.recordedMedians()

        // Assert
        #expect(result.status == 1)
        #expect(result.standardOutput.contains("store.fence\tbudget median 5000 ns\tmeasured 7000 ns\tOVER BUDGET"))
        #expect(result.standardError.contains("nothing was recorded"))
        #expect(recorded == ["store.fence": 4_000])
    }

    /// Recording stores a reporting scenario that misses its budget and prints the miss.
    @Test func benchRecordStoresAReportingScenarioOverItsLimit() throws {
        // Arrange
        let fixture = try BenchFixture(baseline: ["store.fence": 1_000_000])
        try fixture.writeRuns(
            of: "app.firstSyncLargeAccount", medians: [9_000_000_000], p95s: [12_000_000_000],
            gateClass: .reporting, budget: .init(.p95, limit: 10_000_000_000))

        // Act
        let result = try fixture.record()
        let recorded = try fixture.recordedMedians()

        // Assert
        #expect(result.status == 0)
        #expect(
            result.standardOutput.contains(
                "app.firstSyncLargeAccount\tbudget p95 10000000000 ns\tmeasured 12000000000 ns\tOVER BUDGET (reported)"
            ))
        #expect(recorded == ["store.fence": 1_000_000, "app.firstSyncLargeAccount": 9_000_000_000])
    }

    /// A reporting report without a budget is malformed and refused, since there would be nothing to report.
    @Test func benchCompareRefusesAReportingReportWithoutALimit() throws {
        // Arrange
        let fixture = try BenchFixture(baseline: ["store.fence": 1_000_000])
        try fixture.writeRuns(of: "store.fence", medians: [1_000_000], gateClass: .reporting)

        // Act
        let result = try fixture.compare()

        // Assert
        #expect(result.status == 70)
        #expect(result.standardError.contains("cannot read the reports"))
    }

    /// Unknown options are a usage error.
    @Test func benchScriptRejectsAnUnknownOption() throws {
        // Arrange
        let option = "--frobnicate"

        // Act
        let result = try Tooling.run(Tooling.script("bench.sh"), arguments: [option])

        // Assert
        #expect(result.status == 64)
        #expect(result.standardError.contains("bench.sh: unknown argument --frobnicate"))
    }
}

/// A scratch folder holding a baseline and FabricBench reports for the gate to read.
private struct BenchFixture {
    /// The folder everything lives in.
    let folder: URL

    /// The baseline file, which may not exist.
    var baselineURL: URL { folder.appending(path: "baseline.json", directoryHint: .notDirectory) }

    /// The folder of reports.
    private var reportsURL: URL { folder.appending(path: "reports", directoryHint: .isDirectory) }

    /// A fixture whose baseline holds `baseline` medians by scenario, or no baseline file at all.
    init(baseline: [String: Int64]?) throws {
        folder = try Tooling.makeScratchDirectory()
        try FileManager.default.createDirectory(at: reportsURL, withIntermediateDirectories: true)
        if let baseline {
            try Self.baselineJSON(baseline).write(to: baselineURL, atomically: true, encoding: .utf8)
        }
    }

    /// One report per run of `scenario`, each with the given median and, unless `p95s` says otherwise, a
    /// 95th percentile equal to it.
    func writeRuns(
        of scenario: String, medians: [Int64], p95s: [Int64]? = nil, gateClass: FixtureGateClass = .gating,
        budget: FixtureBudget? = nil
    ) throws {
        for (offset, median) in medians.enumerated() {
            let p95 = p95s?[offset] ?? median
            let budgetField = budget.map { ", \"budget\": \($0.json)" } ?? ""
            let report = """
                {"formatVersion": 2, "scenario": "\(scenario)", "runs": 20, "gateClass": "\(gateClass.rawValue)", \
                "medianNanoseconds": \(median), "p95Nanoseconds": \(p95), "p99Nanoseconds": \(p95)\(budgetField)}
                """
            try writeRaw(report, named: "\(scenario).\(offset + 1).json")
        }
    }

    /// A file in the reports folder, as given.
    func writeRaw(_ text: String, named name: String) throws {
        try text.write(
            to: reportsURL.appending(path: name, directoryHint: .notDirectory), atomically: true, encoding: .utf8)
    }

    /// Runs the gate over the reports.
    func compare() throws -> ProcessResult {
        try run(mode: "--compare")
    }

    /// Records the reports into the baseline.
    func record() throws -> ProcessResult {
        try run(mode: "--record")
    }

    /// The medians of the baseline file as the script left it.
    func recordedMedians() throws -> [String: Int64] {
        let data = try Data(contentsOf: baselineURL)
        let decoded = try JSONDecoder().decode(RecordedBaseline.self, from: data)
        return decoded.scenarios.mapValues(\.medianNanoseconds)
    }

    /// Runs `scripts/bench.sh` in `mode` against the fixture's reports and baseline.
    private func run(mode: String) throws -> ProcessResult {
        try Tooling.run(
            Tooling.script("bench.sh"),
            arguments: [mode, "--measurements", reportsURL.path(), "--baseline", baselineURL.path()],
            environment: ["FABRIC_BENCH_HOST": "test-host"])
    }

    /// The baseline file's text.
    private static func baselineJSON(_ medians: [String: Int64]) -> String {
        let scenarios = medians.map { "\"\($0.key)\": {\"medianNanoseconds\": \($0.value)}" }.sorted()
        return "{\"formatVersion\": 1, \"host\": \"test-host\", \"scenarios\": {\(scenarios.joined(separator: ","))}}"
    }
}

/// The gate class a fixture report declares.
private enum FixtureGateClass: String {
    /// A miss fails the build.
    case gating
    /// A miss is only reported.
    case reporting
}

/// The budget a fixture report declares.
private struct FixtureBudget {
    /// `median`, `p95` or `p99`.
    let statistic: String
    /// The limit in nanoseconds.
    let limitNanoseconds: Int64

    /// A budget of `limit` nanoseconds on `statistic`.
    init(_ statistic: FixtureStatistic, limit: Int64) {
        self.statistic = statistic.rawValue
        limitNanoseconds = limit
    }

    /// The budget as the report's JSON object.
    var json: String { "{\"statistic\": \"\(statistic)\", \"limitNanoseconds\": \(limitNanoseconds)}" }
}

/// A statistic a fixture budget can limit.
private enum FixtureStatistic: String {
    /// The median run.
    case median
    /// The 95th percentile.
    case p95
}

/// The part of a baseline file the tests read back.
private struct RecordedBaseline: Decodable {
    /// Medians by scenario.
    let scenarios: [String: RecordedMedian]
}

/// One scenario's recorded median.
private struct RecordedMedian: Decodable {
    /// The median in nanoseconds.
    let medianNanoseconds: Int64
}
