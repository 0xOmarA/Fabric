/// The BB 9.1 target one statistic of a scenario's runs is reported against (owner decision 18, TESTING rule 4).
///
/// The budget table of BB 9.1 states targets such as "under 5 microseconds" or "p95 16 ms". FabricBench never fails a
/// run on a number: `scripts/bench.sh --report` prints each figure beside its target and the previous milestone's
/// figure, and a figure over its target opens a work item whose fix adds the counted test that would have caught it.
/// The scenario's own functional checks (the counts its `iterate` verifies) are what can fail. The target is whole
/// nanoseconds, like every other figure in a report.
///
/// ```swift
/// struct FenceCheck: BenchScenario {
///     let name: ScenarioName
///     let budget: Budget?
///     init() throws(BenchCatalogError) {
///         name = try ScenarioName.declared("store.fence")
///         budget = try Budget.declared(.median, limit: .microseconds(5))
///     }
/// }
/// ```
package struct Budget: Sendable, Hashable, Codable {
    /// The statistic the limit applies to.
    package let statistic: BudgetStatistic
    /// The most the statistic may reach, in nanoseconds; reaching it exactly is within the target.
    package let limitNanoseconds: Int64

    /// The report keys: `limit` carries nanoseconds, as the report's `unit` says.
    private enum CodingKeys: String, CodingKey {
        /// `statistic`.
        case statistic
        /// `limit`.
        case limitNanoseconds = "limit"
    }

    /// A budget of `limit` on `statistic`, refused when `limit` is not positive or exceeds what whole
    /// nanoseconds in an `Int64` can hold.
    package init(_ statistic: BudgetStatistic, limit: Duration) throws(BudgetError) {
        guard let nanoseconds = limit.exactNanoseconds else {
            throw .limitTooLarge(limit)
        }
        guard nanoseconds > 0 else {
            throw .nonPositiveLimit(limit)
        }
        self.statistic = statistic
        limitNanoseconds = nanoseconds
    }
}

extension Budget {
    /// The budget a catalog declares for its scenario; a limit that cannot be met is the catalog's bug,
    /// reported as such.
    package static func declared(_ statistic: BudgetStatistic, limit: Duration) throws(BenchCatalogError) -> Budget {
        do {
            return try Budget(statistic, limit: limit)
        } catch {
            throw .invalidBudget(error)
        }
    }
}

/// The statistic of a scenario's runs that a budget limits.
package enum BudgetStatistic: String, Sendable, Hashable, Codable {
    /// The median run.
    case median
    /// The 95th percentile.
    case p95
    /// The 99th percentile.
    case p99
}

/// Converting a duration to the whole nanoseconds a budget and a report carry.
extension Duration {
    /// The duration in whole nanoseconds, truncated toward zero, or `nil` when it does not fit in an `Int64`
    /// (about 292 years), so a budget refuses an absurd limit instead of trapping on the arithmetic.
    var exactNanoseconds: Int64? {
        let parts = components
        let (scaled, scaleOverflow) = parts.seconds.multipliedReportingOverflow(by: 1_000_000_000)
        let (total, sumOverflow) = scaled.addingReportingOverflow(parts.attoseconds / 1_000_000_000)
        return scaleOverflow || sumOverflow ? nil : total
    }

    /// The duration in whole nanoseconds, held at the `Int64` limit on the side it overflows, for measured
    /// samples where refusing the value would help nobody.
    var saturatedNanoseconds: Int64 {
        exactNanoseconds ?? (self < .zero ? .min : .max)
    }
}

/// Why a budget was refused.
package enum BudgetError: Error, Sendable, Equatable {
    /// A limit of zero or less can never be met.
    case nonPositiveLimit(Duration)
    /// A limit too large to state in whole nanoseconds in an `Int64`.
    case limitTooLarge(Duration)
}
