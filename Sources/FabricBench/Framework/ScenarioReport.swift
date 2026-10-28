package import FabricTestDoubles
package import Foundation

/// The result of measuring one scenario, written as JSON for `scripts/bench.sh --report` (ES 1.10).
///
/// `scripts/bench.sh` runs a scenario several times, takes the median of these reports' figures and prints them
/// beside the scenario's target and the previous release milestone; it never fails on a figure (TESTING rule 4).
/// The keys are a contract with that script and with the `*ReportTests` suites, which write the same shape:
/// `formatVersion`, `scenario`, `unit`, `runs`, `minimum`, `median`, `p95`, `p99`, `maximum` and, when the
/// scenario states one, `budget` (`statistic`, `limit`). Durations are whole nanoseconds so the JSON carries no
/// floating-point rounding.
package struct ScenarioReport: Sendable, Equatable, Codable {
    /// The report layout version; the script refuses reports it does not know.
    package let formatVersion: Int
    /// The scenario's dotted name.
    package let scenario: String
    /// What the figures count: FabricBench measures time only.
    package let unit: ReportUnit
    /// The BB 9.1 target the scenario is reported against, absent when its row states no time.
    package let budget: Budget?
    /// How many measured runs the figures summarise.
    package let runs: Int
    /// The fastest run.
    package let minimum: Int64
    /// The median run, the figure the report compares with the previous milestone.
    package let median: Int64
    /// The 95th percentile by nearest rank.
    package let p95: Int64
    /// The 99th percentile by nearest rank.
    package let p99: Int64
    /// The slowest run.
    package let maximum: Int64

    /// The layout version this build writes.
    package static let currentFormatVersion = 3

    /// A report of `samples` for `scenario`, reported against `budget`.
    package init(scenario: ScenarioName, budget: Budget?, samples: TimingSamples) {
        formatVersion = Self.currentFormatVersion
        self.scenario = scenario.rawValue
        unit = .nanoseconds
        self.budget = budget
        runs = samples.count
        minimum = samples.minimum
        median = samples.median
        p95 = samples.percentile(.p95)
        p99 = samples.percentile(.p99)
        maximum = samples.maximum
    }

    /// The report as sorted-key JSON, so equal reports are equal bytes.
    package func jsonData() throws(ScenarioReportError) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        do {
            return try encoder.encode(self)
        } catch {
            throw .encodingFailed(SystemFailure(error))
        }
    }
}

/// What a report's figures count. The `*ReportTests` suites also write `bytes`, `partsPerMillion` and `count`; FabricBench
/// times operations, so it writes only this.
package enum ReportUnit: String, Sendable, Equatable, Codable {
    /// Whole nanoseconds of the continuous clock.
    case nanoseconds
}

/// Measured durations, at least one, with the statistics a report carries.
///
/// Keeping them sorted in whole nanoseconds makes the median and the nearest-rank percentiles exact integer
/// lookups, with no interpolation to argue about.
package struct TimingSamples: Sendable, Equatable {
    /// The durations in nanoseconds, ascending.
    private let sorted: [Int64]

    /// Validates a non-empty set of durations.
    package init(_ durations: [Duration]) throws(TimingSamplesError) {
        guard !durations.isEmpty else {
            throw .empty
        }
        sorted = durations.map(\.saturatedNanoseconds).sorted()
    }

    /// The number of samples.
    package var count: Int { sorted.count }

    /// The fastest sample.
    package var minimum: Int64 { sorted[0] }

    /// The slowest sample.
    package var maximum: Int64 { sorted[sorted.count - 1] }

    /// The middle sample, or the mean of the two middle samples when the count is even.
    package var median: Int64 {
        let middle = sorted.count / 2
        guard sorted.count.isMultiple(of: 2) else {
            return sorted[middle]
        }
        let sum = Int128(sorted[middle - 1]) + Int128(sorted[middle])
        return Int64(truncatingIfNeeded: sum / 2)
    }

    /// The figure `statistic` names.
    package func value(of statistic: BudgetStatistic) -> Int64 {
        switch statistic {
        case .median: median
        case .p95: percentile(.p95)
        case .p99: percentile(.p99)
        }
    }

    /// The sample at the nearest rank of `percentile`: the smallest sample with at least that share of the
    /// samples at or below it.
    package func percentile(_ percentile: Percentile) -> Int64 {
        let rank = (percentile.percent * sorted.count + 99) / 100
        return sorted[max(rank, 1) - 1]
    }

}

/// A percentile the reports carry.
package enum Percentile: Sendable, Equatable {
    /// The 95th percentile.
    case p95
    /// The 99th percentile.
    case p99

    /// The percentage as a whole number.
    var percent: Int {
        switch self {
        case .p95: 95
        case .p99: 99
        }
    }
}

/// Why samples were refused.
package enum TimingSamplesError: Error, Sendable, Equatable {
    /// A measurement has at least one sample.
    case empty
}

/// Why a report could not be written.
package enum ScenarioReportError: Error, Sendable, Equatable {
    /// The JSON encoder failed.
    case encodingFailed(SystemFailure)
}
