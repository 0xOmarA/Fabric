import FabricCore
import FabricRuntime
import Synchronization

/// A continuous clock for a composed app scene that moves only when the test advances it, so a delay of the process
/// (sync's backoff after a refused `/sync`) passes as an advance rather than as real time (backbone 3.7).
///
/// Its readings are also `ContinuousClock` instants (the system instant when the clock was made plus its offset), so
/// receipts, commit contexts and attention facts of the scene share one timeline. `waitForSleeper(ahead:)` waits on the
/// clock's own park notifications, so a test advances only after the code under test went to sleep.
///
/// ```swift
/// let clock = SceneClock()
/// let open = try await OpenWindow.launch(rooms: 1, time: clock.timeSource, syncJitter: .none)
/// await clock.waitForSleeper(ahead: .seconds(2))
/// clock.advance(by: .seconds(2))
/// ```
final class SceneClock: ContinuousInstantClock, Sendable {
    /// A point on the clock, as the distance from where it started.
    struct Instant: InstantProtocol, Hashable, Sendable {
        /// Time since the clock was made.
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
    private let state = Mutex(SceneClockState())
    /// Notified whenever a sleeper parks.
    private let parked = WakeSignal()
    /// The system instant the clock's start stands for.
    private let anchor = ContinuousClock.now

    /// A clock at its start.
    init() {}

    /// Both clocks of a time source: the scene has no machine sleep to model.
    var timeSource: TimeSource {
        TimeSource(continuous: self, suspending: self, activity: .untracked)
    }

    /// The current instant.
    var now: Instant {
        state.withLock { Instant(offset: $0.now) }
    }

    /// The current instant as a `ContinuousClock` instant.
    var continuousInstant: ContinuousClock.Instant {
        anchor.advanced(by: now.offset)
    }

    /// One nanosecond: timer coalescing is not modelled.
    var minimumResolution: Duration { .nanoseconds(1) }

    /// How far ahead of the clock each parked sleeper's deadline lies, nearest first.
    var parkedLeads: [Duration] {
        state.withLock { state in state.sleepers.values.map { $0.deadline - state.now }.sorted() }
    }

    /// Parks until the clock reaches `deadline`; returns at once when it already has, and throws `CancellationError`
    /// when the task is cancelled first.
    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let ticket = state.withLock { state -> Int in
            state.nextTicket += 1
            return state.nextTicket
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let arrival = state.withLock { state -> SceneArrival in
                    if Task.isCancelled {
                        return .cancelled
                    }
                    if deadline.offset <= state.now {
                        return .due
                    }
                    state.sleepers[ticket] = SceneSleeper(deadline: deadline.offset, continuation: continuation)
                    return .parked
                }
                switch arrival {
                case .due: continuation.resume()
                case .cancelled: continuation.resume(throwing: CancellationError())
                case .parked: parked.notify()
                }
            }
        } onCancel: {
            state.withLock { $0.sleepers.removeValue(forKey: ticket)?.continuation }?.resume(throwing: CancellationError())
        }
    }

    /// Moves forward and wakes every sleeper due, earliest deadline first.
    func advance(by duration: Duration) {
        let due = state.withLock { state -> [CheckedContinuation<Void, any Error>] in
            state.now += max(duration, .zero)
            let due = state.sleepers.filter { $0.value.deadline <= state.now }.sorted { $0.value.deadline < $1.value.deadline }
            due.forEach { state.sleepers.removeValue(forKey: $0.key) }
            return due.map(\.value.continuation)
        }
        due.forEach { $0.resume() }
    }

    /// Returns once a sleeper is parked whose deadline lies exactly `lead` after the clock's current instant, or the
    /// calling task is cancelled. Each delay of the code under test is a sleeper of its own lead (sync's first backoff
    /// with fixed jitter is one 2 s ahead), so a test advances only after that code went to sleep.
    func waitForSleeper(ahead lead: Duration) async {
        while !Task.isCancelled {
            let generation = parked.generation
            if parkedLeads.contains(lead) {
                return
            }
            await parked.wait(since: generation)
        }
    }
}

/// The mutable part of a `SceneClock`.
private struct SceneClockState {
    /// The clock's position.
    var now: Duration = .zero
    /// The last ticket handed out.
    var nextTicket = 0
    /// Parked sleepers by ticket.
    var sleepers: [Int: SceneSleeper] = [:]
}

/// One parked sleeper.
private struct SceneSleeper {
    /// When it wakes.
    let deadline: Duration
    /// How to wake it.
    let continuation: CheckedContinuation<Void, any Error>
}

/// What a sleeper arriving at the clock does.
private enum SceneArrival {
    /// Its deadline has passed.
    case due
    /// Its task was cancelled.
    case cancelled
    /// It waits for an advance.
    case parked
}
