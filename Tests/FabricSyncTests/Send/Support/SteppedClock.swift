import FabricCore
import FabricTestTime
import Foundation
import Synchronization

/// A continuous clock the test moves by hand whose sleepers park until it is moved past their deadline, for the intent
/// engine's retry delays (backbone 4.6): the engine is the only code on it, so each parked sleeper is a retry's.
///
/// Its readings are `ContinuousClock` instants, a fixed anchor taken when the clock is made plus the distance the test
/// moved it (never compared with the real current instant), so every component given its `timeSource` shares one
/// timeline. A test waits for the engine to go to sleep (`waitForSleeper(ahead:)`, woken by the clock's own park
/// notifications) before it moves the clock, so no retry is woken early and nothing waits on real time.
///
/// ```swift
/// let clock = SteppedClock()
/// await clock.waitForSleeper(ahead: .seconds(2))
/// clock.advance(by: .seconds(2))
/// ```
final class SteppedClock: ContinuousInstantClock, Sendable {
    /// The current reading: the anchor taken when the clock was made, a fresh manual clock's continuous instant (so
    /// test code reads no real clock), moved only by `advance(by:)`.
    private let reading = Mutex(ManualClock().continuousInstant)
    /// The parked sleepers, by ticket.
    private let sleepers = Mutex(SteppedSleepers())
    /// Notified whenever a sleeper parks.
    private let parked = WakeSignal()

    /// A clock at its anchor, with no sleepers.
    init() {}

    /// Both clocks of a time source are this clock.
    var timeSource: TimeSource {
        TimeSource(continuous: self, suspending: self, activity: .untracked)
    }

    /// The current reading.
    var now: ContinuousClock.Instant {
        reading.withLock { $0 }
    }

    /// The current reading, already a `ContinuousClock` instant.
    var continuousInstant: ContinuousClock.Instant {
        reading.withLock { $0 }
    }

    /// One nanosecond.
    var minimumResolution: Duration { .nanoseconds(1) }

    /// How far ahead of the clock each parked sleeper's deadline lies, nearest first.
    var parkedLeads: [Duration] {
        let now = reading.withLock { $0 }
        return sleepers.withLock { $0.parked.values.map { now.duration(to: $0.deadline) }.sorted() }
    }

    /// Parks until the clock reaches `deadline`; returns at once when it already has, and throws `CancellationError`
    /// when the task is cancelled first.
    func sleep(until deadline: ContinuousClock.Instant, tolerance: Duration?) async throws {
        let ticket = sleepers.withLock { state -> Int in
            state.lastTicket += 1
            return state.lastTicket
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let now = reading.withLock { $0 }
                let arrival = sleepers.withLock { state -> SteppedArrival in
                    if Task.isCancelled {
                        return .cancelled
                    }
                    if deadline <= now {
                        return .due
                    }
                    state.parked[ticket] = SteppedSleeper(deadline: deadline, continuation: continuation)
                    return .parked
                }
                switch arrival {
                case .due: continuation.resume()
                case .cancelled: continuation.resume(throwing: CancellationError())
                case .parked: parked.notify()
                }
            }
        } onCancel: {
            sleepers.withLock { $0.parked.removeValue(forKey: ticket)?.continuation }?.resume(throwing: CancellationError())
        }
    }

    /// Moves forward and wakes every sleeper due, earliest deadline first.
    func advance(by duration: Duration) {
        let now = reading.withLock { reading in
            reading += max(duration, .zero)
            return reading
        }
        let due = sleepers.withLock { state -> [CheckedContinuation<Void, any Error>] in
            let due = state.parked.filter { $0.value.deadline <= now }.sorted { $0.value.deadline < $1.value.deadline }
            due.forEach { state.parked.removeValue(forKey: $0.key) }
            return due.map(\.value.continuation)
        }
        due.forEach { $0.resume() }
    }

    /// Returns once a sleeper is parked whose deadline lies exactly `lead` after the clock's current reading, or the
    /// calling task is cancelled.
    func waitForSleeper(ahead lead: Duration) async {
        while !Task.isCancelled {
            let generation = parked.generation
            if parkedLeads.contains(lead) {
                return
            }
            await parked.wait(since: generation)
        }
    }

    /// How far ahead of the clock the nearest parked sleeper's deadline lies, once one is parked; `nil` when the calling
    /// task is cancelled first. For a driver that moves the clock through whatever delays the engine waits and records
    /// them, so a delay the test did not expect is reported by its assertions instead of leaving the engine asleep.
    func nearestSleeperLead() async -> Duration? {
        while !Task.isCancelled {
            let generation = parked.generation
            if let lead = parkedLeads.first {
                return lead
            }
            await parked.wait(since: generation)
        }
        return nil
    }
}

/// The parked sleepers of a `SteppedClock`.
private struct SteppedSleepers {
    /// The last ticket handed out.
    var lastTicket = 0
    /// Parked sleepers by ticket.
    var parked: [Int: SteppedSleeper] = [:]
}

/// One parked sleeper.
private struct SteppedSleeper {
    /// When it wakes.
    let deadline: ContinuousClock.Instant
    /// How to wake it.
    let continuation: CheckedContinuation<Void, any Error>
}

/// What a sleeper arriving at the clock does.
private enum SteppedArrival {
    /// Its deadline has passed.
    case due
    /// Its task was cancelled.
    case cancelled
    /// It waits for an advance.
    case parked
}
