import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/bench.sh --report`: the release report over FabricBench and `*ReportTests` figures (BB 9.1 Law 22,
/// ES 1.10; docs/TESTING.md rule 4). No figure fails a run; only a scenario's functional failure does (status 70).
@Suite(.scratchDirectory)
struct BenchScriptTests {
    /// On a machine half as fast as the previous milestone's, with every figure over its target, the report still
    /// exits 0 and marks each figure as a work item beside the median of the runs and the previous figure.
    @Test func benchReportExitsZeroOnASlowerMachineAndMarksWorkItems() async throws {
        // Arrange
        let fixture = try ReportFixture()
        try fixture.writeMilestone("w13", recordedAt: "2026-10-17T00:00:00Z", medians: ["store.fence": 4_000])
        try fixture.writeRuns(
            of: "store.fence", medians: [8_000, 9_000, 30_000, 8_500, 8_200], target: .init(.median, limit: 5_000))

        // Act
        let result = try await fixture.report()

        // Assert
        #expect(result.status == 0)
        #expect(result.standardOutput.contains("against the previous milestone w13"))
        #expect(
            result.standardOutput.contains(
                "store.fence\tmedian 8500 ns\tprevious 4000\t112.5%\tmedian 8500 of 5000 ns, over target\tWORK ITEM"))
        #expect(result.standardOutput.contains("1 figure(s) need a work item"))
        #expect(result.standardError.isEmpty)
    }

    /// A figure exactly 10% worse than the previous milestone and within its target is no work item; one more than
    /// 10% worse is, though the run still passes.
    @Test func benchReportMarksAWorkItemOnlyAboveTenPercentWorse() async throws {
        // Arrange
        let fixture = try ReportFixture()
        try fixture.writeMilestone("w13", recordedAt: "2026-10-17T00:00:00Z", medians: ["sync.commit": 40_000, "job.chunk": 40_000])
        try fixture.writeRuns(of: "sync.commit", medians: [44_000], target: .init(.median, limit: 50_000))
        try fixture.writeRuns(of: "job.chunk", medians: [44_001])

        // Act
        let result = try await fixture.report()

        // Assert
        #expect(result.status == 0)
        #expect(
            result.standardOutput.contains(
                "sync.commit\tmedian 44000 ns\tprevious 40000\t10%\tmedian 44000 of 50000 ns, within target\n"))
        #expect(result.standardOutput.contains("job.chunk\tmedian 44001 ns\tprevious 40000\t10%\tno target\tWORK ITEM"))
    }

    /// The target is held against the statistic it names: a p95 target reads the runs' p95, not their median.
    @Test func benchReportHoldsTheTargetsStatistic() async throws {
        // Arrange
        let fixture = try ReportFixture()
        try fixture.writeRuns(
            of: "app.sendEcho", medians: [8_000_000, 8_000_000, 8_000_000], p95s: [15_000_000, 17_000_000, 18_000_000],
            target: .init(.p95, limit: 16_000_000))

        // Act
        let result = try await fixture.report()

        // Assert
        #expect(result.status == 0)
        #expect(
            result.standardOutput.contains(
                "app.sendEcho\tmedian 8000000 ns\tprevious none\tn/a%\tp95 17000000 of 16000000 ns, over target\tWORK ITEM"))
    }

    /// The previous milestone is the host's report with the latest `recordedAt`, whatever its file name says.
    @Test func benchReportComparesWithTheLatestRecordedMilestone() async throws {
        // Arrange
        let fixture = try ReportFixture()
        try fixture.writeMilestone("z-oldest", recordedAt: "2026-09-01T00:00:00Z", medians: ["store.fence": 1_000])
        try fixture.writeMilestone("a-newest", recordedAt: "2026-10-20T00:00:00Z", medians: ["store.fence": 2_000])
        try fixture.writeRuns(of: "store.fence", medians: [2_000])

        // Act
        let result = try await fixture.report()

        // Assert
        #expect(result.status == 0)
        #expect(result.standardOutput.contains("against the previous milestone a-newest"))
        #expect(result.standardOutput.contains("store.fence\tmedian 2000 ns\tprevious 2000\t0%\tno target\n"))
    }

    /// A newer milestone that holds only some scenarios (a report run of a few report suites) leaves every other
    /// scenario compared with the latest milestone that holds it, never with no previous figure.
    @Test func benchReportComparesEachScenarioWithTheLatestMilestoneHoldingIt() async throws {
        // Arrange
        let fixture = try ReportFixture()
        try fixture.writeMilestone("w13", recordedAt: "2026-10-17T00:00:00Z", medians: ["store.fence": 1_000, "layout.measure": 500])
        try fixture.writeMilestone("w14-access", recordedAt: "2026-11-09T00:00:00Z", medians: ["layout.measure": 400])
        try fixture.writeRuns(of: "store.fence", medians: [1_200])
        try fixture.writeRuns(of: "layout.measure", medians: [400])

        // Act
        let result = try await fixture.report()

        // Assert
        #expect(result.status == 0)
        #expect(result.standardOutput.contains("against the previous milestone w14-access"))
        #expect(result.standardOutput.contains("store.fence\tmedian 1200 ns\tprevious 1000\t20%\tno target\tWORK ITEM\n"))
        #expect(result.standardOutput.contains("layout.measure\tmedian 400 ns\tprevious 400\t0%\tno target\n"))
    }

    /// `--commit-milestone` writes the aggregated report to `<root>/<host>/<name>.json` with the host, milestone,
    /// time and every scenario's figures, and leaves the earlier milestones alone.
    @Test func benchCommitMilestoneWritesTheReportUnderTheHostFolder() async throws {
        // Arrange
        let fixture = try ReportFixture()
        try fixture.writeMilestone("w13", recordedAt: "2026-10-17T00:00:00Z", medians: ["store.fence": 4_000])
        try fixture.writeRuns(of: "store.fence", medians: [3_000, 3_100, 2_900], target: .init(.median, limit: 5_000))

        // Act
        let result = try await fixture.report(extra: ["--commit-milestone", "w14"])
        let written = try fixture.milestone("w14")
        let earlier = try fixture.milestone("w13")

        // Assert
        #expect(result.status == 0)
        #expect(written.host == "test-host")
        #expect(written.milestone == "w14")
        #expect(written.recordedAt == ReportFixture.recordedAt)
        #expect(written.scenarios.keys.sorted() == ["store.fence"])
        #expect(written.scenarios["store.fence"] == MilestoneFigure(unit: "nanoseconds", runs: 3, median: 3_000))
        #expect(earlier.scenarios["store.fence"] == MilestoneFigure(unit: "nanoseconds", runs: 5, median: 4_000))
    }

    /// A milestone is recorded once: naming an existing one is a usage error that leaves the file as it was.
    @Test func benchCommitMilestoneRefusesAnExistingMilestone() async throws {
        // Arrange
        let fixture = try ReportFixture()
        try fixture.writeMilestone("w13", recordedAt: "2026-10-17T00:00:00Z", medians: ["store.fence": 4_000])
        try fixture.writeRuns(of: "store.fence", medians: [9_000])

        // Act
        let result = try await fixture.report(extra: ["--commit-milestone", "w13"])
        let kept = try fixture.milestone("w13")

        // Assert
        #expect(result.status == 64)
        #expect(result.standardError.contains("milestone w13 is already recorded"))
        #expect(kept.scenarios["store.fence"]?.median == 4_000)
    }

    /// A scenario whose functional check fails (its FabricBench run exits non-zero) fails the report with status
    /// 70 and records no milestone, while the other scenarios' figures are still printed.
    @Test func benchReportFailsWithSeventyWhenAScenarioFailsAndRecordsNothing() async throws {
        // Arrange
        let fixture = try ReportFixture()
        let bench = try fixture.writeBenchStandIn(passing: "store.fence", failing: "e2ee.coldStartZeroDecryptions")

        // Act
        let result = try await fixture.run(
            arguments: ["--report", "--runs", "2", "--commit-milestone", "w14"], environment: ["FABRIC_BENCH_BIN": bench.path()])

        // Assert
        #expect(result.status == 70)
        #expect(result.standardOutput.contains("store.fence\tmedian 1000 ns\tprevious none\tn/a%\tno target"))
        #expect(result.standardError.contains("bench.sh: FAILED e2ee.coldStartZeroDecryptions (run 1)"))
        #expect(result.standardError.contains("nothing was recorded"))
        #expect(!FileManager.default.fileExists(atPath: fixture.milestoneURL("w14").path(percentEncoded: false)))
    }

    /// Figures a `*ReportTests` suite wrote (here bytes) join the report through `--include`, in their own unit.
    @Test func benchReportIncludesTheReportSuitesFigures() async throws {
        // Arrange
        let fixture = try ReportFixture()
        try fixture.writeRuns(of: "store.fence", medians: [1_000])
        let included = try Tooling.makeScratchDirectory()
        try ReportFixture.figure(scenario: "agent.footprint", unit: "bytes", median: 30_000_000, p95: 30_000_000)
            .write(to: included.appending(path: "agent.footprint.json"), atomically: true, encoding: .utf8)

        // Act
        let result = try await fixture.report(extra: ["--include", included.path(percentEncoded: false)])

        // Assert
        #expect(result.status == 0)
        #expect(result.standardOutput.contains("agent.footprint\tmedian 30000000 B\tprevious none\tn/a%\tno target"))
        #expect(result.standardOutput.contains("store.fence\tmedian 1000 ns"))
    }

    /// A figure of a format version the script does not know is refused with status 70 rather than skipped, even
    /// when it carries every key of format 3.
    @Test func benchReportRefusesAFigureOfAnotherFormat() async throws {
        // Arrange
        let fixture = try ReportFixture()
        try fixture.writeRaw(
            ReportFixture.figure(scenario: "store.fence", unit: "nanoseconds", median: 1, p95: 1).replacingOccurrences(
                of: #""formatVersion": 3"#, with: #""formatVersion": 4"#), named: "future.json")

        // Act
        let result = try await fixture.report()

        // Assert
        #expect(result.status == 70)
        #expect(result.standardError.contains("cannot read the figures"))
    }

    /// The retired gate modes are unknown options now: nothing compares against a baseline or records one.
    @Test func benchScriptRefusesTheRetiredGateModes() async throws {
        // Arrange
        let script = Tooling.script("bench.sh")

        // Act
        let compare = try await Tooling.run(script, arguments: ["--compare"])
        let record = try await Tooling.run(script, arguments: ["--record"])

        // Assert
        #expect(compare.status == 64)
        #expect(compare.standardError.contains("bench.sh: unknown argument --compare"))
        #expect(record.status == 64)
        #expect(record.standardError.contains("bench.sh: unknown argument --record"))
    }

    /// Unknown options are a usage error.
    @Test func benchScriptRejectsAnUnknownOption() async throws {
        // Arrange
        let option = "--frobnicate"

        // Act
        let result = try await Tooling.run(Tooling.script("bench.sh"), arguments: [option])

        // Assert
        #expect(result.status == 64)
        #expect(result.standardError.contains("bench.sh: unknown argument --frobnicate"))
    }
}

/// A scratch folder holding per-run figure files and a milestone root for the report to read and write.
private struct ReportFixture {
    /// The recording time every fixture run passes, so a written milestone is predictable.
    static let recordedAt = "2026-10-28T12:00:00Z"

    /// The folder everything lives in.
    let folder: URL

    /// The per-run figure files.
    private var figuresURL: URL { folder.appending(path: "figures", directoryHint: .isDirectory) }

    /// The milestone root (`--reports-root`).
    private var rootURL: URL { folder.appending(path: "reports", directoryHint: .isDirectory) }

    /// A fixture with no figures and no milestones.
    init() throws {
        folder = try Tooling.makeScratchDirectory()
        try FileManager.default.createDirectory(at: figuresURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: rootURL.appending(path: "test-host", directoryHint: .isDirectory), withIntermediateDirectories: true)
    }

    /// One figure file per run of `scenario` in nanoseconds, each with the given median and, unless `p95s` says
    /// otherwise, a 95th percentile equal to it.
    func writeRuns(of scenario: String, medians: [Int64], p95s: [Int64]? = nil, target: FixtureTarget? = nil) throws {
        for (offset, median) in medians.enumerated() {
            let text = Self.figure(scenario: scenario, unit: "nanoseconds", median: median, p95: p95s?[offset] ?? median, target: target)
            try writeRaw(text, named: "\(scenario).\(offset + 1).json")
        }
    }

    /// A figure file's text.
    static func figure(scenario: String, unit: String, median: Int64, p95: Int64, target: FixtureTarget? = nil) -> String {
        let budget = target.map { ", \"budget\": \($0.json)" } ?? ""
        return """
            {"formatVersion": 3, "scenario": "\(scenario)", "unit": "\(unit)", "runs": 20, "minimum": 1, \
            "median": \(median), "p95": \(p95), "p99": \(p95), "maximum": \(p95)\(budget)}
            """
    }

    /// A file in the figures folder, as given.
    func writeRaw(_ text: String, named name: String) throws {
        try text.write(to: figuresURL.appending(path: name, directoryHint: .notDirectory), atomically: true, encoding: .utf8)
    }

    /// A milestone report of the fixture's host holding `medians`, each from 5 runs, in nanoseconds.
    func writeMilestone(_ name: String, recordedAt: String, medians: [String: Int64]) throws {
        let scenarios = medians.map { "\"\($0.key)\": {\"unit\": \"nanoseconds\", \"runs\": 5, \"median\": \($0.value)}" }.sorted()
        let text = """
            {"formatVersion": 1, "host": "test-host", "milestone": "\(name)", "recordedAt": "\(recordedAt)", \
            "commit": null, "scenarios": {\(scenarios.joined(separator: ", "))}}
            """
        try text.write(to: milestoneURL(name), atomically: true, encoding: .utf8)
    }

    /// Where milestone `name` of the fixture's host lives.
    func milestoneURL(_ name: String) -> URL {
        rootURL.appending(path: "test-host/\(name).json", directoryHint: .notDirectory)
    }

    /// The milestone report `name` as the script left it.
    func milestone(_ name: String) throws -> MilestoneReport {
        try JSONDecoder().decode(MilestoneReport.self, from: Data(contentsOf: milestoneURL(name)))
    }

    /// A FabricBench stand-in that lists `passing` and `failing`, writes a 1,000 ns figure for every run of
    /// `passing` and exits 70 for `failing`, as a scenario whose functional check failed does.
    func writeBenchStandIn(passing: String, failing: String) throws -> URL {
        let stand = folder.appending(path: "FabricBench", directoryHint: .notDirectory)
        let figure = Self.figure(scenario: passing, unit: "nanoseconds", median: 1_000, p95: 1_000)
        let program = """
            #!/bin/sh
            case "$1" in
                list) printf '%s\\n%s\\n' '\(passing)' '\(failing)' ;;
                run) [ "$2" = '\(passing)' ] || exit 70; printf '%s' '\(figure)' > "$4" ;;
                *) exit 64 ;;
            esac

            """
        try program.write(to: stand, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stand.path(percentEncoded: false))
        return stand
    }

    /// Runs `--report` over the fixture's figures, with `extra` arguments.
    func report(extra: [String] = []) async throws -> ProcessResult {
        try await run(arguments: ["--report", "--measurements", figuresURL.path(percentEncoded: false)] + extra, environment: [:])
    }

    /// Runs `scripts/bench.sh` with `arguments` against the fixture's milestone root and host.
    func run(arguments: [String], environment: [String: String]) async throws -> ProcessResult {
        try await Tooling.run(
            Tooling.script("bench.sh"), arguments: arguments + ["--reports-root", rootURL.path(percentEncoded: false)],
            environment: ["FABRIC_BENCH_HOST": "test-host", "FABRIC_BENCH_RECORDED_AT": Self.recordedAt].merging(environment) { _, new in new })
    }
}

/// The target a fixture figure declares.
private struct FixtureTarget {
    /// `median` or `p95`.
    let statistic: FixtureStatistic
    /// The limit in the figure's unit.
    let limit: Int64

    /// A target of `limit` on `statistic`.
    init(_ statistic: FixtureStatistic, limit: Int64) {
        self.statistic = statistic
        self.limit = limit
    }

    /// The target as the figure's JSON object.
    var json: String { "{\"statistic\": \"\(statistic.rawValue)\", \"limit\": \(limit)}" }
}

/// A statistic a fixture target can name.
private enum FixtureStatistic: String {
    /// The median run.
    case median
    /// The 95th percentile.
    case p95
}

/// The part of a milestone report the tests read back.
private struct MilestoneReport: Decodable {
    /// The host folder's name.
    let host: String
    /// The milestone's name.
    let milestone: String
    /// When it was recorded.
    let recordedAt: String
    /// Figures by scenario.
    let scenarios: [String: MilestoneFigure]
}

/// One scenario's recorded figure, as far as the tests compare it.
private struct MilestoneFigure: Decodable, Equatable {
    /// The unit of the figures.
    let unit: String
    /// Runs aggregated.
    let runs: Int
    /// The median of the runs' medians.
    let median: Int64
}
