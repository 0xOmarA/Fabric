import FabricCore
import FabricRuntime
import FabricStore
import FabricTestTime
import Testing

/// C81 (PN 1.13, DC 2.7): every app startup fault ends in the first interactive frame, the activator path or an
/// actionable error within 5 s of awake time, the bounds measured on an injected clock; registration and ownership
/// never hold the UI back, and a step that ignores cancellation never holds the milestone past its bound.
struct StartupMachineTests {
    /// The fault matrix: each case's milestone, the virtual time it took and the background bounds it started.
    @Test
    func startupFaultMatrixReachesUiOrErrorWithin5s() async {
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
            StartupCase("lock stuck on its thread", lock: .stuck, readers: .answer(.ready)),
            StartupCase("readers stuck on a lock", lock: .answer(.acquired), readers: .stuck),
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
                "lock stuck on its thread: error timedOut instanceLock after 500 ms, bounds []",
                "readers stuck on a lock: error timedOut readers after 3000 ms, bounds []",
            ])
    }
}

extension StartupMachineTests {
    /// The agent's startup ends in the milestone its standing reads (PN 1.2.4, agent access 2.3): delivery wanted runs
    /// and loads accounts; agent access alone serves with no accounts or on demand, without loading accounts; every
    /// dormancy stays dormant. Only a running agent enters the accounts phase.
    @Test func agentStartupEndsInTheMilestoneOfItsStanding() async {
        // Arrange
        let standings: [WantedOutcome] = [
            .wanted, .serving(.noAccounts), .serving(.onDemand), .dormant(.userTurnedOff), .dormant(.noAccounts), .dormant(.notTheRegisteredCopy),
        ]

        // Act
        var outcomes: [String] = []
        for standing in standings {
            let progress = RecordingProgress()
            let machine = StartupMachine(time: ManualTimeSource().timeSource, progress: progress)
            let milestone = await machine.runAgent(StandingSteps(wanted: standing))
            outcomes.append("\(Self.describe(milestone)): \(progress.recorded.joined(separator: ", "))")
        }

        // Assert
        #expect(
            outcomes == [
                "running: entered launching, entered status, entered wanted, entered accounts",
                "serving noAccounts: entered launching, entered status, entered wanted",
                "serving onDemand: entered launching, entered status, entered wanted",
                "dormant userTurnedOff: entered launching, entered status, entered wanted",
                "dormant noAccounts: entered launching, entered status, entered wanted",
                "dormant notTheRegisteredCopy: entered launching, entered status, entered wanted",
            ])
    }

    /// A short text of an agent milestone.
    private static func describe(_ milestone: AgentStartupMilestone) -> String {
        switch milestone {
        case .exitDuplicate: "exitDuplicate"
        case .running: "running"
        case .serving(.noAccounts): "serving noAccounts"
        case .serving(.onDemand): "serving onDemand"
        case .dormant(.userTurnedOff): "dormant userTurnedOff"
        case .dormant(.noAccounts): "dormant noAccounts"
        case .dormant(.notTheRegisteredCopy): "dormant notTheRegisteredCopy"
        }
    }
}

/// Agent startup steps that take the lock, write the status and read one standing, each at once.
private struct StandingSteps: AgentStartupSteps {
    /// The standing `readWanted` answers.
    let wanted: WantedOutcome

    /// Acquired.
    func takeAgentLock() async -> InstanceLockOutcome {
        .acquired
    }

    /// Written.
    func writeStatus() async -> StatusOutcome {
        .written
    }

    /// The standing.
    func readWanted() async -> WantedOutcome {
        wanted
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

    /// Runs the app machine as a tracked task of a manual time source, advancing the clock only while a step is slow,
    /// hangs or is stuck, each advance exactly the production bound of the phase that waits (in two steps, so a phase
    /// that times out a millisecond early is named), and describes the result; a stuck step is released only after the
    /// milestone was reached.
    func run() async -> String {
        let time = ManualTimeSource()
        let steps = FaultyAppSteps(clock: time.continuous, lock: lock, readers: readers)
        let progress = RecordingProgress()
        let machine = StartupMachine(time: time.timeSource, progress: progress)
        let running = time.activity.root("test.startup") { await machine.runApp(steps) }
        await time.settle()
        if case .after(let delay, _) = lock {
            await time.advance(by: delay)
        }
        let bound: Duration? =
            switch (lock, readers) {
            case (.hang, _), (.stuck, _): StartupMachine.instanceLockBound
            case (.answer(.acquired), .hang), (.after(_, .acquired), .hang), (.answer(.acquired), .stuck): StartupMachine.readersBound
            default: nil
            }
        var early: [String] = []
        if let bound {
            await time.advance(by: bound - .milliseconds(1))
            early = progress.recorded.filter { $0.hasPrefix("timedOut") }
            await time.advance(by: .milliseconds(1))
        }
        let milestone = await running.value
        steps.releaseStuck()
        let bounds = steps.backgroundBounds.map { "\($0.components.seconds) s" }.joined(separator: ", ")
        let offset = time.continuous.now.offset.components
        let elapsed = offset.seconds * 1_000 + offset.attoseconds / 1_000_000_000_000_000
        let before = early.isEmpty ? "" : ", early \(early.joined(separator: ", "))"
        return "\(name): \(Self.describe(milestone)) after \(elapsed) ms, bounds [\(bounds)]\(before)"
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
