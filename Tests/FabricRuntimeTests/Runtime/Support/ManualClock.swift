import FabricCore
import FabricRuntime
import Synchronization

/// A clock that moves only when a test advances it, waking the sleepers whose deadline it passes; tests wait for a
/// component to park (`waitForSleepers`) before they advance, so nothing depends on scheduling.
final class ManualClock: Clock, Sendable {
    /// A point on the clock, as the distance from its start.
    struct Instant: InstantProtocol, Hashable, Sendable {
        /// Time since the clock was created.
        let offset: Duration

        /// The instant `duration` later.
        func advanced(by duration: Duration) -> Instant {
            Instant(offset: offset + duration)
        }

        /// The duration from `self` to `other`.
        func duration(to other: Instant) -> Duration {
            other.offset - offset
        }

        /// Orders by offset.
        static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    /// The position and the parked sleepers.
    private let state = Mutex(ManualClockState())
    /// Woken whenever a sleeper parks.
    private let parked = WakeSignal()
    /// Woken whenever a sleep is asked for.
    private let asked = WakeSignal()

    /// A clock at its start.
    init() {}

    /// The current instant.
    var now: Instant {
        state.withLock { Instant(offset: $0.now) }
    }

    /// One nanosecond.
    var minimumResolution: Duration { .nanoseconds(1) }

    /// The number of parked sleepers.
    var sleepers: Int {
        state.withLock { $0.sleepers.count }
    }

    /// How far ahead of the clock every sleep asked for so far was, parked or not, in order: the timers components
    /// armed, also after they ended (a 6-hour timer asks for a sleep 6 hours ahead).
    var sleepLeads: [Duration] {
        state.withLock { $0.leads }
    }

    /// Parks until the clock reaches `deadline`.
    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let ticket = state.withLock { $0.issue(until: deadline.offset) }
        asked.notify()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let parkedNow = state.withLock { state -> ManualArrival in
                    if Task.isCancelled {
                        return .cancelled
                    }
                    if deadline.offset <= state.now {
                        return .due
                    }
                    state.sleepers[ticket] = ManualSleeper(deadline: deadline.offset, continuation: continuation)
                    return .parked
                }
                switch parkedNow {
                case .due: continuation.resume()
                case .cancelled: continuation.resume(throwing: CancellationError())
                case .parked: parked.notify()
                }
            }
        } onCancel: {
            state.withLock { $0.sleepers.removeValue(forKey: ticket)?.continuation }?.resume(throwing: CancellationError())
        }
    }

    /// Moves forward and wakes every sleeper due.
    func advance(by duration: Duration) {
        let due = state.withLock { state -> [CheckedContinuation<Void, any Error>] in
            state.now += duration
            let due = state.sleepers.filter { $0.value.deadline <= state.now }
            due.keys.forEach { state.sleepers.removeValue(forKey: $0) }
            return due.values.sorted { $0.deadline < $1.deadline }.map(\.continuation)
        }
        due.forEach { $0.resume() }
    }

    /// Returns once a sleep `lead` ahead of the clock was asked for, or the calling task is cancelled.
    func waitForSleep(ahead lead: Duration) async {
        while !Task.isCancelled {
            let generation = asked.generation
            if sleepLeads.contains(lead) {
                return
            }
            await asked.wait(since: generation)
        }
    }

    /// Returns once at least `count` sleepers are parked.
    func waitForSleepers(_ count: Int) async {
        while sleepers < count {
            let generation = parked.generation
            if sleepers >= count {
                return
            }
            await parked.wait(since: generation)
            if Task.isCancelled {
                return
            }
        }
    }
}

/// An `InstantClock` over a `ManualClock`: continuous-clock instants that start at the real `now` of creation and move
/// only with the manual clock.
struct ManualInstantClock: InstantClock {
    /// The manual clock.
    let manual: ManualClock
    /// The real instant at the manual clock's start.
    let base: ContinuousClock.Instant

    /// A clock starting now.
    init(manual: ManualClock) {
        self.manual = manual
        base = ContinuousClock.now
    }

    /// The base plus the manual offset.
    func now() -> ContinuousClock.Instant {
        base + manual.now.offset
    }

    /// Sleeps on the manual clock until `deadline`.
    func sleep(until deadline: ContinuousClock.Instant) async throws {
        try await manual.sleep(until: ManualClock.Instant(offset: deadline - base), tolerance: nil)
    }
}

/// The mutable part of a manual clock.
private struct ManualClockState {
    /// The position.
    var now: Duration = .zero
    /// Parked sleepers by ticket.
    var sleepers: [Int: ManualSleeper] = [:]
    /// How far ahead of `now` every sleep asked for was, in order.
    private(set) var leads: [Duration] = []
    /// The next ticket.
    private var next = 0

    /// A fresh ticket for a sleep until `deadline`, whose lead is recorded.
    mutating func issue(until deadline: Duration) -> Int {
        leads.append(deadline - now)
        defer { next += 1 }
        return next
    }
}

/// A parked sleeper.
private struct ManualSleeper {
    /// When it wakes.
    let deadline: Duration
    /// How to wake it.
    let continuation: CheckedContinuation<Void, any Error>
}

/// What an arriving sleeper does.
private enum ManualArrival {
    /// Its deadline passed.
    case due
    /// Its task was cancelled.
    case cancelled
    /// It parked.
    case parked
}
