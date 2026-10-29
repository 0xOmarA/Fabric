package import FabricCore
internal import Synchronization

/// The homeserver's clock as the encryption service reads it (backbone 3.7, EI E9): session creation is stamped
/// with it, time-based rotation compares against it, and the seven-day device-list revalidation measures with
/// it. It is the newest `Date` header seen, advanced by the time elapsed since, never a local wall-clock reading.
///
/// ```swift
/// guard case .known(let now) = clock.now() else { return .waiting(.homeserverTimeUnknown, ...) }
/// ```
package protocol HomeserverClock: Sendable {
    /// The homeserver's time now, or unknown before any response carried a `Date`.
    func now() -> Knowledge<ServerInstant>
}

/// A homeserver clock fed with the `Date` of responses (`Received.serverDate`): it answers with the newest
/// instant observed, advanced by the continuous time elapsed since it was observed, so sleep counts as it does
/// on the server.
///
/// An earlier instant than the current estimate never moves the clock back: responses arrive out of order,
/// and a rotation deadline must not be postponed by a slow response.
///
/// ```swift
/// let clock = ObservedHomeserverClock(continuous: TimeSource.system.continuous)
/// if case .known(let date) = received.serverDate { clock.observe(date) }
/// ```
package final class ObservedHomeserverClock: HomeserverClock {
    /// Elapsed continuous time since the clock was created.
    private let elapsed: OpenedClock
    /// The newest observation.
    private let latest = Mutex(HomeserverObservation.none)

    /// A clock measuring elapsed time on `continuous`. It only reads the clock, so it counts no tasks.
    package init(continuous: any Clock<Duration>) {
        elapsed = OpenedClock(continuous, activity: .untracked)
    }

    /// Records the homeserver's `Date` of a response received now.
    package func observe(_ instant: ServerInstant) {
        let at = elapsed.elapsed()
        latest.withLock { observation in
            switch observation {
            case .none:
                observation = .at(instant, observedAt: at)
            case .at(let held, let heldAt):
                if instant > held.advanced(by: at - heldAt) {
                    observation = .at(instant, observedAt: at)
                }
            }
        }
    }

    /// The newest instant advanced by the time since it was observed.
    package func now() -> Knowledge<ServerInstant> {
        let at = elapsed.elapsed()
        return latest.withLock { observation in
            switch observation {
            case .none: .unknown(.notYetLoaded)
            case .at(let instant, let observedAt): .known(instant.advanced(by: at - observedAt))
            }
        }
    }
}

/// What an `ObservedHomeserverClock` has seen.
private enum HomeserverObservation: Sendable {
    /// No response carried a `Date` yet.
    case none
    /// The newest instant and when, on the elapsed clock, it was observed.
    case at(ServerInstant, observedAt: Duration)
}
