package import FabricTestDoubles
package import Foundation

/// The result of measuring one scenario, written as JSON for `scripts/bench.sh` to gate on (ES 1.10).
///
/// `scripts/bench.sh` runs a scenario several times, compares the median of these reports' medians with the
/// committed baseline and holds the median of the budgeted statistic to the scenario's budget, so the keys
/// here are a contract with that script: `scenario`, `gateClass`, `budget` and the statistic's key are what
/// the gate reads, the rest is for people and traces. Durations are whole nanoseconds so the JSON carries no
/// floating-point rounding.
package struct ScenarioReport: Sendable, Equatable, Codable {
    /// The report layout version; the script refuses reports it does not know.
    package let formatVersion: Int
    /// The scenario's dotted name.
    package let scenario: String
    /// Whether a miss fails the build or is only reported.
    package let gateClass: GateClass
    /// The absolute limit the scenario declares, absent when only the baseline gates it.
    package let budget: Budget?
    /// How many measured runs the figures summarise.
    package let runs: Int
    /// The fastest run.
    package let minNanoseconds: Int64
    /// The median run, the figure the regression gate compares.
    package let medianNanoseconds: Int64
    /// The 95th percentile by nearest rank.
    package let p95Nanoseconds: Int64
    /// The 99th percentile by nearest rank.
    package let p99Nanoseconds: Int64
    /// The slowest run.
    package let maxNanoseconds: Int64

    /// The layout version this build writes.
    package static let currentFormatVersion = 2

    /// A report of `samples` for `scenario`, which is held to `gate`.
    package init(scenario: ScenarioName, gate: ScenarioGate, samples: TimingSamples) {
        formatVersion = Self.currentFormatVersion
        self.scenario = scenario.rawValue
        gateClass = gate.gateClass
        budget = gate.budget
        runs = samples.count
        minNanoseconds = samples.minimum
        medianNanoseconds = samples.median
        p95Nanoseconds = samples.percentile(.p95)
        p99Nanoseconds = samples.percentile(.p99)
        maxNanoseconds = samples.maximum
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

/// Measured durations, at least one, with the statistics the gate needs.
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
