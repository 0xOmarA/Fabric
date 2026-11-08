package import Foundation
package import Testing

/// The report suites (`*ReportTests`, owner decision 18, docs/TESTING.md rule 4): suites that measure wall-clock
/// time, footprint or CPU of a real run and write the figures into the release report, never failing on a number.
///
/// They run only when `FABRIC_REPORT=1`, which `scripts/test.sh report` sets at release milestones; every other run
/// skips them. Each figure goes to standard output as one `REPORT` line and, when `FABRIC_REPORT_DIR` names a
/// folder, into `<folder>/<scenario>.json` in the figure format of `scripts/bench.sh` (format 3, the shape of
/// FabricBench's `ScenarioReport`), which `bench.sh --report --include <folder>` joins to the FabricBench scenarios.
/// A report suite still fails on what it checks functionally (a call that never connects, a message never shown).
///
/// This lives in the trait module because it is the one support module every test target links and the only one
/// allowed to import `Testing` (BB G4); the figure format is a JSON contract, so FabricBench, an executable that
/// may not link `Testing`, writes the same keys with its own type.
///
/// ```swift
/// @Suite(.reportRun) struct CallSetupReportTests {
///     @Test func callSetupReport() async throws {
///         try ReportRun.record(try ReportFigure(scenario: "call.setup", durations: samples, target: target))
///     }
/// }
/// ```
package enum ReportRun {
    /// Whether this test process runs the report suites.
    package static var isOn: Bool {
        ProcessInfo.processInfo.environment["FABRIC_REPORT"] == "1"
    }

    /// Prints `figure` as one line and writes it into the report folder, when the run names one.
    package static func record(_ figure: ReportFigure) throws(ReportRunFailure) {
        FileHandle.standardOutput.write(Data((figure.line + "\n").utf8))
        guard let folder = ProcessInfo.processInfo.environment["FABRIC_REPORT_DIR"], !folder.isEmpty else {
            return
        }
        try write(figure, into: URL(filePath: folder, directoryHint: .isDirectory))
    }

    /// Writes `figure` as `<folder>/<scenario>.json`, replacing an earlier figure of the scenario.
    package static func write(_ figure: ReportFigure, into folder: URL) throws(ReportRunFailure) {
        let file = folder.appending(path: "\(figure.scenario).json", directoryHint: .notDirectory)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try encoder.encode(figure).write(to: file, options: .atomic)
        } catch {
            throw .writeFailed(file.path(percentEncoded: false), String(describing: error))
        }
    }
}

/// The `.reportRun` spelling of the report suites' condition at call sites.
extension Trait where Self == ConditionTrait {
    /// Enabled only in a report run (`ReportRun.isOn`).
    package static var reportRun: Self {
        .enabled(if: ReportRun.isOn, "report run only: scripts/test.sh report (FABRIC_REPORT=1)")
    }
}

/// One measured figure of a report suite: the statistics of its samples in one unit, and the BB 9.1 target it is
/// read against, when its row states one.
package struct ReportFigure: Sendable, Equatable, Codable {
    /// The figure format `scripts/bench.sh` reads.
    package let formatVersion: Int
    /// The dotted scenario name, unique within the report.
    package let scenario: String
    /// What the figures count.
    package let unit: ReportFigureUnit
    /// How many samples the figures summarise.
    package let runs: Int
    /// The smallest sample.
    package let minimum: Int64
    /// The median sample (the mean of the middle pair, rounded down, for an even count).
    package let median: Int64
    /// The 95th percentile by nearest rank.
    package let p95: Int64
    /// The 99th percentile by nearest rank.
    package let p99: Int64
    /// The largest sample.
    package let maximum: Int64
    /// The target, absent when the row states none.
    package let budget: FigureTarget?

    /// The figure format this build writes.
    package static let currentFormatVersion = 3

    /// The figure of measured durations, in whole nanoseconds.
    package init(scenario: String, durations: [Duration], target: FigureTarget? = nil) throws(ReportRunFailure) {
        try self.init(scenario: scenario, unit: .nanoseconds, samples: durations.map(Self.nanoseconds), target: target)
    }

    /// The figure of `samples` counted in `unit` (bytes of a footprint, parts per million of a CPU share).
    package init(scenario: String, unit: ReportFigureUnit, samples: [Int64], target: FigureTarget? = nil) throws(ReportRunFailure) {
        guard !samples.isEmpty else {
            throw .noSamples(scenario)
        }
        let sorted = samples.sorted()
        formatVersion = Self.currentFormatVersion
        self.scenario = scenario
        self.unit = unit
        runs = sorted.count
        minimum = sorted[0]
        maximum = sorted[sorted.count - 1]
        let middle = sorted.count / 2
        median =
            sorted.count.isMultiple(of: 2)
            ? Int64(truncatingIfNeeded: (Int128(sorted[middle - 1]) + Int128(sorted[middle])) / 2) : sorted[middle]
        p95 = Self.nearestRank(95, of: sorted)
        p99 = Self.nearestRank(99, of: sorted)
        budget = target
    }

    /// The line printed for people reading the run's log.
    var line: String {
        let target = budget.map { " target \($0.statistic.rawValue) \($0.limit)" } ?? ""
        return "REPORT \(scenario) median \(median) p95 \(p95) max \(maximum) \(unit.rawValue) over \(runs) samples\(target)"
    }

    /// The sample at the nearest rank of `percent`.
    private static func nearestRank(_ percent: Int, of sorted: [Int64]) -> Int64 {
        let rank = (percent * sorted.count + 99) / 100
        return sorted[max(rank, 1) - 1]
    }

    /// A duration in whole nanoseconds, held at the `Int64` limit when it does not fit.
    private static func nanoseconds(_ duration: Duration) -> Int64 {
        let parts = duration.components
        let (scaled, scaleOverflow) = parts.seconds.multipliedReportingOverflow(by: 1_000_000_000)
        let (total, sumOverflow) = scaled.addingReportingOverflow(parts.attoseconds / 1_000_000_000)
        guard !scaleOverflow, !sumOverflow else {
            return duration < .zero ? .min : .max
        }
        return total
    }
}

/// What a report figure counts, as `scripts/bench.sh` names it.
package enum ReportFigureUnit: String, Sendable, Equatable, Codable {
    /// Whole nanoseconds.
    case nanoseconds
    /// Bytes (a footprint).
    case bytes
    /// Parts per million (a CPU share).
    case partsPerMillion
    /// Occurrences (frames over a frame's time, for one).
    case count
}

/// A BB 9.1 target in the figure's unit.
package struct FigureTarget: Sendable, Equatable, Codable {
    /// The statistic it applies to.
    package let statistic: FigureStatistic
    /// The most the statistic may reach, in the figure's unit.
    package let limit: Int64

    /// A target of `limit` on `statistic`.
    package init(_ statistic: FigureStatistic, limit: Int64) {
        self.statistic = statistic
        self.limit = limit
    }
}

/// The statistic a target names.
package enum FigureStatistic: String, Sendable, Equatable, Codable {
    /// The median sample.
    case median
    /// The 95th percentile.
    case p95
    /// The 99th percentile.
    case p99
}

/// Why a report figure could not be made or written.
package enum ReportRunFailure: Error, Sendable, Equatable {
    /// A figure needs at least one sample.
    case noSamples(String)
    /// The figure file could not be written.
    case writeFailed(String, String)
}
