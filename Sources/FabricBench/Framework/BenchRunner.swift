internal import FabricTestScratch
internal import Foundation

/// Runs one scenario and summarises its timings (ES 1.10: warm-ups, then measured runs on `ContinuousClock`).
///
/// The runner owns the sequence, not the scenario: `prepare` once, the warm-ups, the measured runs, then
/// `teardown` whether or not a run failed. A run that throws fails the whole measurement, because a
/// duration taken from a failed operation would be reported as if the operation had worked.
///
/// ```swift
/// let report = try await BenchRunner().measure(scenario)
/// ```
package struct BenchRunner: Sendable {
    /// A runner.
    package init() {}

    /// Prepares, runs and tears down `scenario` inside a scratch scope of its own, returning the summary of its
    /// measured runs.
    ///
    /// The scope (FabricTestScratch) is where `BenchWorkspace` puts the scenario's files, and it deletes them
    /// when the measurement ends, even when `prepare` failed and `teardown` never ran.
    package func measure(_ scenario: some BenchScenario) async throws(BenchFailure) -> ScenarioReport {
        do {
            return try await withScratchDirectory(named: "bench-\(scenario.name)") {
                (_: URL) async throws(BenchFailure) -> ScenarioReport in
                try await measureInScope(scenario)
            }
        } catch {
            throw error.folded { .preparation(.scratchUnavailable($0)) }
        }
    }

    /// `measure` once the scope is open.
    private func measureInScope(_ scenario: some BenchScenario) async throws(BenchFailure) -> ScenarioReport {
        try await scenario.prepare()
        let samples = try await withTeardown(of: scenario) { () async throws(BenchFailure) in
            try await runAll(scenario)
        }
        do {
            return ScenarioReport(scenario: scenario.name, budget: scenario.budget, samples: try TimingSamples(samples))
        } catch {
            throw .iteration(.noMeasuredRuns)
        }
    }

    /// Runs `body`, then tears the scenario down on success and on failure alike.
    private func withTeardown<Value>(
        of scenario: some BenchScenario, _ body: () async throws(BenchFailure) -> Value
    ) async throws(BenchFailure) -> Value {
        do {
            let value = try await body()
            await scenario.teardown()
            return value
        } catch {
            await scenario.teardown()
            throw error
        }
    }

    /// The warm-ups, then the measured runs, each measured on the continuous clock.
    private func runAll(_ scenario: some BenchScenario) async throws(BenchFailure) -> [Duration] {
        let plan = scenario.plan
        for _ in 0..<plan.warmups {
            try await scenario.iterate()
        }
        var samples: [Duration] = []
        samples.reserveCapacity(plan.measuredRuns)
        let clock = ContinuousClock()
        for _ in 0..<plan.measuredRuns {
            let start = clock.now
            try await scenario.iterate()
            samples.append(start.duration(to: clock.now))
        }
        return samples
    }
}
