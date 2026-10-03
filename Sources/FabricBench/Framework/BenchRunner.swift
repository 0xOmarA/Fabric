/// Runs one scenario and summarises its timings (ES 1.10: warm-ups, then measured runs on `ContinuousClock`).
///
/// The runner owns the sequence, not the scenario: `prepare` once, the warm-ups, the measured runs, then
/// `teardown` whether or not a run failed. A run that throws fails the whole measurement, because a
/// duration taken from a failed operation would pass a gate it should not.
///
/// ```swift
/// let report = try await BenchRunner().measure(scenario)
/// ```
package struct BenchRunner: Sendable {
    /// A runner.
    package init() {}

    /// Prepares, runs and tears down `scenario`, returning the summary of its measured runs.
    package func measure(_ scenario: some BenchScenario) async throws(BenchFailure) -> ScenarioReport {
        try await scenario.prepare()
        let samples = try await withTeardown(of: scenario) { () async throws(BenchFailure) in
            try await runAll(scenario)
        }
        do {
            return ScenarioReport(scenario: scenario.name, gate: scenario.gate, samples: try TimingSamples(samples))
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
