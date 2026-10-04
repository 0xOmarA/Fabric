package import FabricCore
internal import Synchronization

/// This process's estimate of the homeserver's clock: the newest `Date` header it has seen plus the continuous
/// clock's time since (backbone 3.7, EI 1.10).
///
/// The refresh schedule is persisted on the homeserver clock, so deciding whether a token is due needs "now" on
/// that clock. The local wall clock is never consulted (Law 14, auth report A6): a Mac whose clock is hours off
/// still refreshes on the server's schedule. Every response whose `Date` header the process sees can feed the
/// estimate; the owner's refresher feeds its own token answers, and the runtime feeds its `/sync` answers. The
/// continuous clock counts sleep, so a Mac that slept through a token's whole lifetime wakes with an estimate
/// already past `expires_at`.
///
/// ```swift
/// let estimate = ServerClockEstimate(time: .system)
/// estimate.observe(received.serverDate)
/// if case .known(let now) = estimate.now { schedule.phase(at: now) }
/// ```
package final class ServerClockEstimate: Sendable {
    /// The continuous clock the elapsed time is measured on.
    private let clock: ElapsedClock
    /// The observation the estimate extrapolates from.
    private let anchor = Mutex(ClockAnchor.nothingSeen)

    /// An estimate that has seen no `Date` yet, measuring elapsed time on `time.continuous`.
    package init(time: TimeSource) {
        clock = ElapsedClock(time.continuous)
    }

    /// Takes `serverDate` into account when it is known and newer than the current estimate, so an answer that
    /// was delayed in flight never moves the estimate backwards.
    package func observe(_ serverDate: Knowledge<ServerInstant>) {
        guard case .known(let date) = serverDate else {
            return
        }
        let observedAt = clock.now
        anchor.withLock { anchor in
            switch anchor {
            case .nothingSeen:
                anchor = .seen(date, at: observedAt)
            case .seen(let previous, let previousAt):
                if previous.advanced(by: previousAt.duration(to: observedAt)) <= date {
                    anchor = .seen(date, at: observedAt)
                }
            }
        }
    }

    /// The homeserver's time now, or `unknown(.notYetLoaded)` before this process has seen any `Date` header.
    package var now: Knowledge<ServerInstant> {
        let current = clock.now
        return anchor.withLock { anchor in
            switch anchor {
            case .nothingSeen: .unknown(.notYetLoaded)
            case .seen(let date, let at): .known(date.advanced(by: at.duration(to: current)))
            }
        }
    }
}

/// What the estimate extrapolates from.
private enum ClockAnchor: Sendable {
    /// No `Date` header seen in this process.
    case nothingSeen
    /// The newest `Date` seen, and when on the continuous clock it was seen.
    case seen(ServerInstant, at: ElapsedInstant)
}
