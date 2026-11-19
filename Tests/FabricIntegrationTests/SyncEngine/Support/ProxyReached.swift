import FabricTestHarness
import Testing

extension FaultProxy {
    /// Waits until `measure` reaches `count`, records an issue naming the proxy's state when it is past `count` then,
    /// and returns that state. A wait for exactly `count` never ends once the count passes it between two of the
    /// proxy's readings, and only the runner's hang guard stopped such a wait, after 300 s and with no sentence
    /// (2026-11-18). Use it for a count that grows only, or for one a test's own rule keeps at `count` at most (a
    /// hold or delay rule of `times: count`), so reaching it once means it is there.
    ///
    /// ```swift
    /// try await fixture.net.proxy.reached(.blackHoles, 1)
    /// ```
    @discardableResult
    func reached(_ measure: PendingMeasure, _ count: Int, sourceLocation: SourceLocation = #_sourceLocation) async throws -> ProxyPending {
        let pending = try await awaitPending(measure, .atLeast(count))
        let reached = measure.count(in: pending)
        #expect(reached == count, "\(measure) reads \(reached) where the test expects \(count): \(pending)", sourceLocation: sourceLocation)
        return pending
    }
}
