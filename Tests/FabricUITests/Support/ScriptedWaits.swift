import FabricCore
import FabricTestTime
import FabricPresentation
import Observation
import Synchronization
import Testing

@testable import FabricUI

/// The gateway can deliberately deliver a late response after cancellation. A held call must
/// count as idle so a manual clock can reach the deadline while the call is suspended.
final class Gate: Sendable {
    /// The calls that reached the gate.
    let arrivals = CountWaiters()
    /// Whether the gate is open, and the callers waiting at it.
    private let state = Mutex(GateState())

    /// A closed gate.
    init() {}

    /// Counts the caller and returns once the gate is open (at once when it is).
    func wait() async {
        await TrackedContinuation.wait { (continuation: TrackedResumer<Void, Never>) in
            let open = state.withLock { state -> Bool in
                if state.isOpen {
                    return true
                }
                state.waiting.append(continuation)
                return false
            }
            arrivals.increment()
            if open {
                continuation.resume(returning: ())
            }
        }
    }

    /// Opens the gate and releases every caller waiting at it.
    func open() {
        let released = state.withLock { state -> [TrackedResumer<Void, Never>] in
            state.isOpen = true
            defer { state.waiting.removeAll() }
            return state.waiting
        }
        released.forEach { $0.resume(returning: ()) }
    }
}

private struct GateState {
    /// Whether the gate was opened.
    var isOpen = false
    /// The callers waiting for it.
    var waiting: [TrackedResumer<Void, Never>] = []
}

/// How a wait for a scripted event ended.
private enum ArrivalEnd: Sendable {
    /// The event came.
    case arrived
    /// The model's work ended without it.
    case settled
}

/// The first of two waits to end: each side reports its end once and the first report resumes the test.
private final class ArrivalRace: Sendable {
    /// The first end, or the test parked for it.
    private enum Stage {
        /// Nothing ended and nobody waits.
        case open
        /// The test waits for the first end.
        case waiting(CheckedContinuation<ArrivalEnd, Never>)
        /// This side ended first.
        case ended(ArrivalEnd)
        /// The test took the first end.
        case taken
    }

    /// Where the race stands.
    private let stage = Mutex(Stage.open)

    /// Reports that one side ended; only the first report counts.
    func report(_ end: ArrivalEnd) {
        let waiting = stage.withLock { stage -> CheckedContinuation<ArrivalEnd, Never>? in
            switch stage {
            case .open:
                stage = .ended(end)
                return nil
            case .waiting(let continuation):
                stage = .taken
                return continuation
            case .ended, .taken:
                return nil
            }
        }
        waiting?.resume(returning: end)
    }

    /// The first end, at once when a side already ended.
    func first() async -> ArrivalEnd {
        await withCheckedContinuation { (continuation: CheckedContinuation<ArrivalEnd, Never>) in
            let ended = stage.withLock { stage -> ArrivalEnd? in
                if case .ended(let end) = stage {
                    stage = .taken
                    return end
                }
                stage = .waiting(continuation)
                return nil
            }
            if let ended {
                continuation.resume(returning: ended)
            }
        }
    }
}

extension StateModel {
    /// Returns once `arrival` returns, the event a scripted double or a sheet signals (a call reached its gate, a stage
    /// was asked), or once this model's work has settled without it. In the second case the event can no longer come:
    /// the test records the failure at once and goes on to its assertions, which fail too, instead of waiting for the
    /// runner's hang guard (docs/TESTING.md 2: absence is asserted at quiescence).
    ///
    /// The model's tasks run on the main actor, so a model whose operation is held at a gate never settles while it is
    /// held, and a model that never started the operation settles at once: the outcome does not depend on scheduling.
    /// Both sides are cancelled and awaited before this returns, so no wait outlives it.
    @MainActor
    func awaitArrival(
        _ arrival: @escaping @MainActor () async -> Void, _ event: Comment, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        if case .settled = await firstEnd(arrival) {
            Issue.record("the model settled before \(event)", sourceLocation: sourceLocation)
        }
    }

    /// Returns once this model's work has settled or `stages` asks the user for a stage, whichever comes first, and
    /// records nothing: for a test whose right outcome is either, or whose wrong outcome is the sheet asking where the
    /// form should have ended. A wait on settling alone would hang once the model's operation is suspended on the
    /// sheet; this one ends there, so the test's assertions name the wrong outcome.
    @MainActor
    func settledOrAsking(_ stages: UIAStageModel) async {
        _ = await firstEnd { await stages.untilAsking() }
    }

    /// Races `arrival` against this model settling and returns which ended first; both sides are cancelled and awaited
    /// before it returns, so no wait outlives it.
    @MainActor
    private func firstEnd(_ arrival: @escaping @MainActor () async -> Void) async -> ArrivalEnd {
        let race = ArrivalRace()
        let arriving = Task { @MainActor in
            await arrival()
            race.report(.arrived)
        }
        let settling = Task { @MainActor in
            await self.settled()
            race.report(.settled)
        }
        let end = await race.first()
        arriving.cancel()
        settling.cancel()
        await arriving.value
        await settling.value
        return end
    }

    /// Returns once `count` calls reached `gate`, or records a failure once this model settled without them.
    @MainActor
    func awaitHeld(at gate: Gate, count: Int = 1, sourceLocation: SourceLocation = #_sourceLocation) async {
        await awaitArrival({ await gate.arrivals.wait(atLeast: count) }, "\(count) call(s) reached the gate", sourceLocation: sourceLocation)
    }

    /// Returns once `stages` asks the user for a stage, or records a failure once this model settled without asking.
    @MainActor
    func awaitAsking(_ stages: UIAStageModel, sourceLocation: SourceLocation = #_sourceLocation) async {
        await awaitArrival({ await stages.untilAsking() }, "the stage sheet asked", sourceLocation: sourceLocation)
    }
}

extension UIAStageModel {
    /// Returns once the sheet asks for a stage (at once when it does), or when the calling task is cancelled.
    @MainActor
    func untilAsking() async {
        while state == .idle, !Task.isCancelled {
            await nextChange()
        }
    }
}

extension StateModel {
    /// Returns at the next change of `state`, or when the calling task is cancelled, whichever comes first.
    @MainActor
    func nextChange() async {
        let wake = ChangeWake()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                withObservationTracking {
                    _ = state
                } onChange: {
                    wake.fire()
                }
                wake.park(continuation)
            }
        } onCancel: {
            wake.fire()
        }
    }
}

/// One wake-up of `nextChange()`, raised by an observed change or by cancellation, whichever comes first and in
/// either order relative to the wait being parked; it resumes the wait exactly once.
private final class ChangeWake: Sendable {
    /// Where the wake-up stands.
    private enum Stage {
        /// Nothing happened yet.
        case idle
        /// The wait is parked and not yet woken.
        case parked(CheckedContinuation<Void, Never>)
        /// Woken: a parked wait resumes at once.
        case fired
    }

    private let stage = Mutex(Stage.idle)

    /// Raises the wake-up, resuming the parked wait when there is one.
    func fire() {
        let waiting = stage.withLock { stage -> CheckedContinuation<Void, Never>? in
            defer { stage = .fired }
            if case .parked(let continuation) = stage {
                return continuation
            }
            return nil
        }
        waiting?.resume()
    }

    /// Parks `continuation`, or resumes it at once when the wake-up was raised first.
    func park(_ continuation: CheckedContinuation<Void, Never>) {
        let fired = stage.withLock { stage -> Bool in
            if case .fired = stage {
                return true
            }
            stage = .parked(continuation)
            return false
        }
        if fired {
            continuation.resume()
        }
    }
}
