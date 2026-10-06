import FabricRuntime
import FabricStore
import Testing

/// C81 (PN 1.13, DC 2.7): every app startup fault ends in the first interactive frame, the activator path or an
/// actionable error within 5 s of awake time, the bounds measured on an injected clock; registration and ownership
/// never hold the UI back.
struct StartupMachineTests {
    /// The fault matrix: each case's milestone, the virtual time it took and the background bounds it started.
    @Test func startupFaultMatrixReachesUiOrErrorWithin5s() async {
        // Arrange
        let cases: [StartupCase] = [
            StartupCase("healthy", lock: .answer(.acquired), readers: .answer(.ready)),
            StartupCase("another instance runs", lock: .answer(.heldByAnotherInstance), readers: .hang),
            StartupCase("lock file unopenable", lock: .answer(.failed(.io(code: 13))), readers: .hang),
            StartupCase("lock never granted", lock: .hang, readers: .answer(.ready)),
            StartupCase("account store corrupt", lock: .answer(.acquired), readers: .answer(.failed(.storage(.corrupt)))),
            StartupCase("registry unreadable", lock: .answer(.acquired), readers: .answer(.failed(.registryUnavailable(.diskFull)))),
            StartupCase("readers hang", lock: .answer(.acquired), readers: .hang),
            StartupCase("slow lock then readers hang", lock: .after(.milliseconds(499), .acquired), readers: .hang),
        ]

        // Act
        var outcomes: [String] = []
        for startupCase in cases {
            outcomes.append(await startupCase.run())
        }

        // Assert
        #expect(
            outcomes == [
                "healthy: interactive after 0 ms, bounds [15 s, 10 s]",
                "another instance runs: activator after 0 ms, bounds []",
                "lock file unopenable: error instanceLock after 0 ms, bounds []",
                "lock never granted: error timedOut instanceLock after 500 ms, bounds []",
                "account store corrupt: error storage after 0 ms, bounds []",
                "registry unreadable: error registry after 0 ms, bounds []",
                "readers hang: error timedOut readers after 3000 ms, bounds []",
                "slow lock then readers hang: error timedOut readers after 3499 ms, bounds []",
            ])
    }
}

/// One row of the fault matrix and how to drive it on a manual clock.
private struct StartupCase {
    /// The row's name.
    let name: String
    /// The lock step's behaviour.
    let lock: StepBehaviour<InstanceLockOutcome>
    /// The readers step's behaviour.
    let readers: StepBehaviour<ReadersOutcome>

    /// A row.
    init(_ name: String, lock: StepBehaviour<InstanceLockOutcome>, readers: StepBehaviour<ReadersOutcome>) {
        self.name = name
        self.lock = lock
        self.readers = readers
    }

    /// Runs the app machine, advancing the clock only while a step is slow or hangs, and describes the result.
    func run() async -> String {
        let clock = ManualClock()
        let steps = FaultyAppSteps(clock: clock, lock: lock, readers: readers)
        let machine = StartupMachine(clock: clock, progress: RecordingProgress())
        let running = Task { await machine.runApp(steps) }
        if case .after(let delay, _) = lock {
            await clock.waitForSleepers(2)
            clock.advance(by: delay)
        }
        switch (lock, readers) {
        case (.hang, _):
            await steps.waitForHang()
            await clock.waitForSleepers(1)
            clock.advance(by: StartupMachine.instanceLockBound)
        case (.answer(.acquired), .hang), (.after(_, .acquired), .hang):
            await steps.waitForHang()
            await clock.waitForSleepers(1)
            clock.advance(by: StartupMachine.readersBound)
        default:
            break
        }
        let milestone = await running.value
        let bounds = steps.backgroundBounds.map { "\($0.components.seconds) s" }.joined(separator: ", ")
        let offset = clock.now.offset.components
        let elapsed = offset.seconds * 1_000 + offset.attoseconds / 1_000_000_000_000_000
        return "\(name): \(Self.describe(milestone)) after \(elapsed) ms, bounds [\(bounds)]"
    }

    /// A short text of a milestone.
    private static func describe(_ milestone: StartupMilestone) -> String {
        switch milestone {
        case .interactive: "interactive"
        case .activator: "activator"
        case .actionableError(.instanceLock): "error instanceLock"
        case .actionableError(.storage): "error storage"
        case .actionableError(.registryUnavailable): "error registry"
        case .actionableError(.phaseTimedOut(let phase)): "error timedOut \(phase.name)"
        }
    }
}
