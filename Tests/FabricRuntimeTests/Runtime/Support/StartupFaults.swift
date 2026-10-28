import FabricCore
import FabricRuntime
import FabricStore
import Synchronization

/// How one injected step behaves.
enum StepBehaviour<Outcome: Sendable>: Sendable {
    /// Answers at once.
    case answer(Outcome)
    /// Answers after this much time on the manual clock.
    case after(Duration, Outcome)
    /// Never answers; ends only when cancelled.
    case hang
    /// Ignores cancellation and answers only when the test releases it, as a step blocked on a thread or on a SQLite
    /// lock does.
    case stuck
}

/// App startup steps with injected faults, timed on a manual clock.
final class FaultyAppSteps: AppStartupSteps {
    /// The clock slow steps wait on.
    private let clock: ManualClock
    /// What taking the instance lock does.
    private let lock: StepBehaviour<InstanceLockOutcome>
    /// What opening the readers does.
    private let readers: StepBehaviour<ReadersOutcome>
    /// The bounds the background phases were started with.
    private let started = Mutex<[Duration]>([])
    /// The number of steps hanging now.
    private let hanging = Mutex(0)
    /// Woken when a step starts to hang.
    private let hung = WakeSignal()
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

    /// Returns once a step hangs.
    func waitForHang() async {
        while hanging.withLock({ $0 }) == 0 {
            let generation = hung.generation
            if hanging.withLock({ $0 }) > 0 {
                return
            }
            await hung.wait(since: generation)
            if Task.isCancelled {
                return
            }
        }
    }

    /// Lets every stuck step return, and every later one return at once, so no step outlives its test.
    func releaseStuck() {
        let parked = stuck.withLock { stuck -> [CheckedContinuation<Void, Never>] in
            guard case .holding(let parked) = stuck else {
                return []
            }
            stuck = .released
            return parked
        }
        parked.forEach { $0.resume() }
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
            hanging.withLock { $0 += 1 }
            hung.notify()
            let (stream, continuation) = AsyncStream<Never>.makeStream()
            for await _ in stream {}
            continuation.finish()
            hanging.withLock { $0 -= 1 }
            return cancelled
        case .stuck:
            hanging.withLock { $0 += 1 }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let parked = stuck.withLock { stuck -> Bool in
                    guard case .holding(let parked) = stuck else {
                        return false
                    }
                    stuck = .holding(parked + [continuation])
                    return true
                }
                if parked {
                    hung.notify()
                } else {
                    continuation.resume()
                }
            }
            hanging.withLock { $0 -= 1 }
            return cancelled
        }
    }
}

/// The stuck steps of a `FaultyAppSteps`.
private enum StuckSteps {
    /// These steps wait for the release.
    case holding([CheckedContinuation<Void, Never>])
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
