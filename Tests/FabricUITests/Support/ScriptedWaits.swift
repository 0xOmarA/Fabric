import FabricPresentation
import Observation
import Synchronization
import Testing

@testable import FabricUI

/// A count of events that a test can wait for on the event itself: a scripted double counts the calls that reached it
/// (or the answers it gave), and `until(_:)` returns when the count reaches a number, with no polling and no clock.
///
/// The wait ends early only when the waiting task is cancelled, which happens when it lost a race against the model's
/// own settling (`StateModel.awaitArrival(_:_:sourceLocation:)`), so a call that never comes fails the test at once.
///
/// ```swift
/// let answers = Arrivals()
/// answers.record()
/// await answers.until(1)
/// ```
final class Arrivals: Sendable {
    /// The count and the parked waits.
    private let state = Mutex(ArrivalsState())

    /// No event yet.
    init() {}

    /// The number of events so far.
    var count: Int {
        state.withLock { $0.count }
    }

    /// Counts one event and resumes every wait it satisfies.
    func record() {
        let ready = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.count += 1
            let count = state.count
            let ready = state.waits.filter { $0.value.count <= count }
            for ticket in ready.keys {
                state.waits[ticket] = nil
            }
            return ready.values.map(\.continuation)
        }
        ready.forEach { $0.resume() }
    }

    /// Returns once `count` events were recorded (at once when they were), or when the calling task is cancelled.
    func until(_ count: Int) async {
        let ticket = state.withLock { state -> UInt64 in
            state.lastTicket &+= 1
            return state.lastTicket
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let ready = state.withLock { state -> Bool in
                    if state.count >= count || state.cancelled.remove(ticket) != nil {
                        return true
                    }
                    state.waits[ticket] = ArrivalWait(count: count, continuation: continuation)
                    return false
                }
                if ready {
                    continuation.resume()
                }
            }
        } onCancel: {
            let cancelled = state.withLock { state -> CheckedContinuation<Void, Never>? in
                guard let wait = state.waits.removeValue(forKey: ticket) else {
                    state.cancelled.insert(ticket)
                    return nil
                }
                return wait.continuation
            }
            cancelled?.resume()
        }
        state.withLock { _ = $0.cancelled.remove(ticket) }
    }
}

/// The state of an `Arrivals`.
private struct ArrivalsState {
    /// The events so far.
    var count = 0
    /// The parked waits, by ticket.
    var waits: [UInt64: ArrivalWait] = [:]
    /// Tickets whose wait was cancelled before it parked.
    var cancelled: Set<UInt64> = []
    /// The last ticket handed out.
    var lastTicket: UInt64 = 0
}

/// One parked wait of an `Arrivals`.
private struct ArrivalWait {
    /// The count it waits for.
    let count: Int
    /// Resumed once the count is reached or the wait is cancelled.
    let continuation: CheckedContinuation<Void, Never>
}

/// A gate a scripted call waits at until the test opens it, so a test controls when a request ends; it counts the
/// calls that reached it, so the test waits for a held call on that event (`StateModel.awaitHeld(at:count:)`).
///
/// ```swift
/// let release = Gate()
/// script.search = { _, _ in await release.wait(); return .page(page) }
/// model.search(text: "old", server: nil)
/// await model.awaitHeld(at: release)
/// release.open()
/// await model.settled()
/// ```
final class Gate: Sendable {
    /// The calls that reached the gate.
    let arrivals = Arrivals()
    /// Whether the gate is open, and the callers waiting at it.
    private let state = Mutex(GateState())

    /// A closed gate.
    init() {}

    /// Counts the caller and returns once the gate is open (at once when it is).
    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let open = state.withLock { state -> Bool in
                if state.isOpen {
                    return true
                }
                state.waiting.append(continuation)
                return false
            }
            arrivals.record()
            if open {
                continuation.resume()
            }
        }
    }

    /// Opens the gate and releases every caller waiting at it.
    func open() {
        let released = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.isOpen = true
            defer { state.waiting.removeAll() }
            return state.waiting
        }
        released.forEach { $0.resume() }
    }
}

/// The state of a `Gate`.
private struct GateState {
    /// Whether the gate was opened.
    var isOpen = false
    /// The callers waiting for it.
    var waiting: [CheckedContinuation<Void, Never>] = []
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
        await awaitArrival({ await gate.arrivals.until(count) }, "\(count) call(s) reached the gate", sourceLocation: sourceLocation)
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

    /// The stage.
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
