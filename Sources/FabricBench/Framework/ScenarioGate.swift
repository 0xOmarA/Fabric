/// How a scenario's result affects the build, and the absolute limit it is held to (BB 9.1 Law 22).
///
/// Every row of the budget table fails the build when missed or regressed by more than 10% against the
/// committed baseline, except the rows marked reported (ES-B18, ES-B19), which are recorded for the owner and
/// never fail anything. A scenario declares which kind it is, so `scripts/bench.sh` can tell the two apart
/// without a list of names of its own. A reported row has no meaning without the limit it reports against,
/// so only a gating scenario may leave the budget out, and then only the baseline gates it.
///
/// ```swift
/// struct FenceCheck: BenchScenario {
///     let name: ScenarioName
///     let gate: ScenarioGate
///     init() throws(BenchCatalogError) {
///         name = try ScenarioName.declared("store.fence")
///         gate = .gating(budget: try Budget.declared(.median, limit: .microseconds(5)))
///     }
/// }
/// ```
package enum ScenarioGate: Sendable, Hashable {
    /// A miss or a regression fails the build. Without a budget only the regression against the baseline
    /// applies.
    case gating(budget: Budget?)
    /// A miss or a regression is printed and recorded and never fails the build.
    case reporting(budget: Budget)

    /// The class the report carries.
    package var gateClass: GateClass {
        switch self {
        case .gating: .gating
        case .reporting: .reporting
        }
    }

    /// The limit the scenario is measured against, if it has one.
    package var budget: Budget? {
        switch self {
        case .gating(let budget): budget
        case .reporting(let budget): budget
        }
    }
}

/// Whether a scenario can fail the build, as written into its report.
package enum GateClass: String, Sendable, Hashable, Codable {
    /// A miss or a regression fails the build.
    case gating
    /// A miss or a regression is reported to the owner only.
    case reporting
}

/// An absolute limit on one statistic of a scenario's measured runs.
///
/// The budget table of BB 9.1 states limits such as "under 5 microseconds" or "p95 16 ms". The baseline gate
/// cannot enforce those on its own: a baseline recorded while a scenario was already over its limit would
/// pass at that figure for ever. The limit is whole nanoseconds, like every other figure in a report.
package struct Budget: Sendable, Hashable, Codable {
    /// The statistic the limit applies to.
    package let statistic: BudgetStatistic
    /// The most the statistic may reach, in nanoseconds; reaching it exactly is within budget.
    package let limitNanoseconds: Int64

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
