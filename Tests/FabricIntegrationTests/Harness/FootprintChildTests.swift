import Darwin
import Foundation
import Testing

/// `FootprintChild`, which the long suite's footprint budgets (ES-B15, EI 1.33) measure in: the measurement comes from
/// a process of its own, so no other suite of this process lands between a baseline and a peak.
@Suite(.serialized)
struct FootprintChildTests {
    /// A workload measured by `FootprintChild` reports the process it ran in, and that is not this test process: a
    /// `measure` that ran the workload here would read the footprint every parallel suite of the target moves.
    @Test(.timeLimit(.minutes(2)))
    func workloadIsMeasuredInAProcessOfItsOwn() async throws {
        // Arrange
        let workload = FootprintWorkload.idle

        // Act
        let report = try await FootprintChild.measure(workload)

        // Assert
        guard case .measured(let measurement) = report else {
            Issue.record("the child measured nothing: \(report)")
            return
        }
        #expect(measurement.process != getpid())
        #expect(measurement.outcome == .idle)
        #expect(measurement.baseline > 0)
    }
}
