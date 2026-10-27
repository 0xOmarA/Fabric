import Darwin
import Foundation
import Testing

/// `FootprintChild`, which the long suite's footprint budgets (ES-B15, EI 1.33) measure in: the measurement comes from
/// a process of its own, so no other suite of this process lands between a baseline and a peak, and it names the
/// allocator mode it was read in.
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

    /// The child reports the allocator mode of the environment it was launched with, which it inherits from this
    /// process: ES-B15's oracle refuses a reading that was not taken in the space-efficient mode, so a child that
    /// reported a fixed mode would let a default-mode reading through or refuse every reading.
    @Test(.timeLimit(.minutes(2)))
    func childReportsTheAllocatorModeItWasLaunchedIn() async throws {
        // Arrange
        let inherited = AllocatorMode(launchEnvironment: ProcessInfo.processInfo.environment)

        // Act
        let report = try await FootprintChild.measure(.idle)

        // Assert
        guard case .measured(let measurement) = report else {
            Issue.record("the child measured nothing: \(report)")
            return
        }
        #expect(measurement.allocator == inherited)
    }

    /// Only `MallocSpaceEfficient=1` is the space-efficient mode: the allocator leaves a freed 64 MB in the footprint
    /// with `0`, `2` or `yes`, and without the variable.
    @Test(arguments: [
        AllocatorModeCase(value: "1", mode: .spaceEfficient), AllocatorModeCase(value: "0", mode: .standard),
        AllocatorModeCase(value: "2", mode: .standard), AllocatorModeCase(value: "yes", mode: .standard),
        AllocatorModeCase(value: nil, mode: .standard),
    ])
    func allocatorModeFollowsTheLaunchVariable(_ example: AllocatorModeCase) {
        // Arrange
        var environment = ["PATH": "/usr/bin"]
        environment["MallocSpaceEfficient"] = example.value

        // Act
        let mode = AllocatorMode(launchEnvironment: environment)

        // Assert
        #expect(mode == example.mode)
    }
}

/// A value of `MallocSpaceEfficient` (or none) and the allocator mode it launches a process in.
struct AllocatorModeCase: Sendable, CustomTestStringConvertible {
    /// The variable's value; `nil` leaves it out.
    let value: String?
    /// The mode it selects.
    let mode: AllocatorMode

    /// The value, so each case is named by it.
    var testDescription: String { value ?? "unset" }
}
