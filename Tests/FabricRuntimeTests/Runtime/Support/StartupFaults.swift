import FabricCore
import FabricRuntime
import FabricStore
import FabricTestTime
import Synchronization

/// How one injected step behaves.
enum StepBehaviour<Outcome: Sendable>: Sendable {
    /// Answers at once.
    case answer(Outcome)
    /// Answers after this much time on the manual clock.
    case after(Duration, Outcome)
    /// Never answers; ends only when cancelled (a tracked wait).
    case hang
    /// Ignores cancellation and answers only when the test releases it, as a step blocked on a thread or on a SQLite
    /// lock does: an external wait, which a manual clock's `advance` does not wait for.
    case stuck
}

/// App startup steps with injected faults, timed on a manual clock; every wait of a step is a tracked or an external
/// wait, so the clock's `settle` and `advance` see the machine parked behind it.
final class FaultyAppSteps: AppStartupSteps {
    /// The clock slow steps wait on.
    private let clock: ManualClock
    /// What taking the instance lock does.
    private let lock: StepBehaviour<InstanceLockOutcome>
    /// What opening the readers does.
    private let readers: StepBehaviour<ReadersOutcome>
    /// The bounds the background phases were started with.
    private let started = Mutex<[Duration]>([])
    /// The steps that ignore cancellation, parked until `releaseStuck()`.
    private let stuck = Mutex(StuckSteps.holding([]))

    /// Steps behaving as given.
    init(clock: ManualClock, lock: StepBehaviour<InstanceLockOutcome>, readers: StepBehaviour<ReadersOutcome>) {
        self.clock = clock
        self.lock = lock
        self.readers = readers
    }

    /// The bounds `startBackgroundPhases` received.
    var backgroundBounds: [Duration] {
        started.withLock { $0 }
    }

    /// Runs the lock step.
    func takeInstanceLock() async -> InstanceLockOutcome {
        await perform(lock, cancelled: .heldByAnotherInstance)
    }

    /// Runs the readers step.
    func openReaders() async -> ReadersOutcome {
        await perform(readers, cancelled: .ready)
    }

    /// Records the bounds and returns at once, as the protocol requires; the phases themselves would hang.
    func startBackgroundPhases(registration: Duration, ownership: Duration) async {
        started.withLock { $0 = [registration, ownership] }
    }

    /// Lets every stuck step return, and every later one return at once, so no step outlives its test.
    func releaseStuck() {
        let parked = stuck.withLock { stuck -> [TrackedResumer<Void, Never>] in
            guard case .holding(let parked) = stuck else {
                return []
            }
            stuck = .released
            return parked
        }
        parked.forEach { $0.resume(returning: ()) }
    }

    /// Plays `behaviour`; a cancelled wait answers `cancelled`, which the machine discards.
    private func perform<Outcome: Sendable>(_ behaviour: StepBehaviour<Outcome>, cancelled: Outcome) async -> Outcome {
        switch behaviour {
        case .answer(let outcome):
            return outcome
        case .after(let delay, let outcome):
            do {
                try await clock.sleep(until: clock.now.advanced(by: delay), tolerance: nil)
                return outcome
            } catch {
                return cancelled
            }
        case .hang:
            let never = TrackedStream<Never>.makeStream()
            for await _ in never.stream {}
            never.continuation.finish()
            return cancelled
        case .stuck:
            await ExternalWait.wait(on: "test.stuckStep") { (resumer: TrackedResumer<Void, Never>) in
                let parked = stuck.withLock { stuck -> Bool in
                    guard case .holding(let parked) = stuck else {
                        return false
                    }
                    stuck = .holding(parked + [resumer])
                    return true
                }
                if !parked {
                    resumer.resume(returning: ())
                }
            }
            return cancelled
        }
    }
}

/// The stuck steps of a `FaultyAppSteps`.
private enum StuckSteps {
    /// These steps wait for the release.
    case holding([TrackedResumer<Void, Never>])
    /// Released: every stuck step returns at once.
    case released
}

/// The progress a startup published, in order.
final class RecordingProgress: StartupProgressSink {
    /// Every event as text.
    private let events = Mutex<[String]>([])

    /// An empty record.
    init() {}

    /// The events so far.
    var recorded: [String] {
        events.withLock { $0 }
    }

    /// Records a phase start.
    func entered(_ phase: StartupPhase) async {
        events.withLock { $0.append("entered \(phase.name)") }
    }

    /// Records a timeout.
    func timedOut(_ phase: StartupPhase) async {
        events.withLock { $0.append("timedOut \(phase.name)") }
    }

    /// Records the milestone.
    func reached(_ milestone: StartupMilestone) async {
        events.withLock { $0.append("reached") }
    }
}
