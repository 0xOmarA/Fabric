package import FabricCore
internal import Synchronization
internal import os

/// The homeserver's clock as the encryption service reads it (backbone 3.7, EI E9): session creation is stamped
/// with it, time-based rotation compares against it, and the seven-day device-list revalidation measures with
/// it. It is the newest `Date` header seen, advanced by the time elapsed since; the Mac's clock stands in only once the
/// server answered without a readable `Date` and never gave one (`ObservedHomeserverClock`).
///
/// ```swift
/// guard case .known(let now) = clock.now() else { return .waiting(.homeserverTimeUnknown, ...) }
/// switch clock.reading() { case .server(let now): ...; case .macStandIn(let now): ...; case .unknown: ... }
/// ```
package protocol HomeserverClock: Sendable {
    /// The homeserver's time now, the Mac's standing in for it, or unknown before any response was answered.
    func now() -> Knowledge<ServerInstant>
    /// The time now and which clock tells it.
    func reading() -> HomeserverReading
}

extension HomeserverClock {
    /// A clock that only knows the homeserver's time: what `now()` answers, on the server's clock.
    package func reading() -> HomeserverReading {
        if case .known(let now) = now() {
            return .server(now)
        }
        return .unknown
    }
}

/// The time a homeserver clock tells and which clock it comes from.
///
/// A persisted instant (a session's creation, a list's validation) was stamped on the homeserver's clock; under
/// `macStandIn` it may be on another clock than `now`, so a comparison that must never come out late (a session's
/// rotation period) cannot be made against it (`SessionAging`).
package enum HomeserverReading: Sendable, Equatable {
    /// No response was answered yet.
    case unknown
    /// The homeserver's clock: the newest readable `Date`, advanced by the time since.
    case server(ServerInstant)
    /// The Mac's clock, standing in because the server answered without a readable `Date` and never gave one.
    case macStandIn(ServerInstant)

    /// The instant, whichever clock told it.
    package var instant: ServerInstant? {
        switch self {
        case .unknown: nil
        case .server(let now), .macStandIn(let now): now
        }
    }
}

/// A homeserver clock fed with the `Date` of responses (`Received.serverDate`): it answers with the newest
/// instant observed, advanced by the continuous time elapsed since it was observed, so sleep counts as it does
/// on the server.
///
/// An earlier instant than the current estimate never moves the clock back: responses arrive out of order,
/// and a rotation deadline must not be postponed by a slow response.
///
/// A server behind a proxy that drops its `Date`, doubles it into a value that is no date, or garbles it never tells
/// its time. So once an answer came without a readable `Date` (`observeUndated()`) while none was ever seen, the
/// Mac's clock stands in (`HomeserverReading.macStandIn`, logged once): a send or verification the user asked for
/// goes ahead instead of waiting for a time that will not come. The stand-in never goes back, and the first readable
/// `Date` ends it. Before any answer the time stays unknown; a clock made without a Mac clock (`init(continuous:)`)
/// never stands in.
///
/// ```swift
/// let clock = ObservedHomeserverClock(time: environment.time)
/// if case .known(let date) = received.serverDate { clock.observe(date) } else { clock.observeUndated() }
/// ```
package final class ObservedHomeserverClock: HomeserverClock {
    /// How far the Mac's clock may be from the server's before the first `Date` is logged as far off.
    package static let farOff = Duration.seconds(300)

    /// Elapsed continuous time since the clock was created.
    private let elapsed: OpenedClock
    /// The Mac's clock, which stands in when the server tells no time; nil when it never does.
    private let mac: MacClock?
    /// What the clock has seen.
    private let state = Mutex(ClockState())

    /// A clock measuring elapsed time on `time`'s continuous clock, with `time`'s Mac clock to stand in. It only reads
    /// the clocks, so it counts no tasks.
    package init(time: TimeSource) {
        elapsed = OpenedClock(time.continuous, activity: .untracked)
        mac = time.mac
    }

    /// A clock measuring elapsed time on `continuous` that only ever tells the server's time: a test's or tool's.
    package init(continuous: any Clock<Duration>) {
        elapsed = OpenedClock(continuous, activity: .untracked)
        mac = nil
    }

    /// Records the homeserver's `Date` of a response received now.
    package func observe(_ instant: ServerInstant) {
        let at = elapsed.elapsed()
        let macNow = mac?.now()
        let notice = state.withLock { state -> ClockNotice? in
            let first = state.notice(for: instant, mac: macNow)
            switch state.observation {
            case .none:
                state.observation = .at(instant, observedAt: at)
            case .at(let held, let heldAt):
                if instant > held.advanced(by: at - heldAt) {
                    state.observation = .at(instant, observedAt: at)
                }
            }
            return first
        }
        notice?.log()
    }

    /// Records an answer received now that carried no readable `Date`: the first such answer before any `Date` makes the
    /// Mac's clock stand in.
    package func observeUndated() {
        guard mac != nil else {
            return
        }
        let began = state.withLock { state -> Bool in
            guard case .none = state.observation, !state.undated else {
                return false
            }
            state.undated = true
            return true
        }
        if began {
            Log.crypto.notice("the homeserver's answers carry no readable Date header; this Mac's clock stands in for the server's time")
        }
    }

    /// The newest instant advanced by the time since it was observed, or the Mac's time while it stands in.
    package func now() -> Knowledge<ServerInstant> {
        reading().instant.map { .known($0) } ?? .unknown(.notYetLoaded)
    }

    /// The time now and which clock tells it.
    package func reading() -> HomeserverReading {
        let at = elapsed.elapsed()
        let macNow = mac?.now()
        return state.withLock { state in
            switch state.observation {
            case .at(let instant, let observedAt):
                return .server(instant.advanced(by: at - observedAt))
            case .none:
                guard state.undated, let macNow else {
                    return .unknown
                }
                let standIn = max(macNow, state.standIn ?? macNow)
                state.standIn = standIn
                return .macStandIn(standIn)
            }
        }
    }
}

/// What an `ObservedHomeserverClock` has seen.
private struct ClockState {
    /// The newest `Date`.
    var observation = HomeserverObservation.none
    /// Whether an answer without a readable `Date` came while none was seen.
    var undated = false
    /// The latest stand-in time answered, so the stand-in never goes back when the Mac's clock is set back.
    var standIn: ServerInstant?

    /// What the first `Date` says to the log, when it is the first: the stand-in ends, or the Mac's clock is far off.
    func notice(for instant: ServerInstant, mac: ServerInstant?) -> ClockNotice? {
        guard case .none = observation else {
            return nil
        }
        if undated {
            return .standInEnded
        }
        guard let mac else {
            return nil
        }
        let apart = mac.duration(to: instant)
        let distance = apart < .zero ? .zero - apart : apart
        guard distance > ObservedHomeserverClock.farOff else {
            return nil
        }
        return .farOff(minutes: distance.components.seconds / 60, serverAhead: apart > .zero)
    }
}

/// A line the clock logs once.
private enum ClockNotice {
    /// A readable `Date` ended the Mac's stand-in.
    case standInEnded
    /// The first `Date` is this far from the Mac's clock; the server's is used.
    case farOff(minutes: Int64, serverAhead: Bool)

    /// Logs it.
    func log() {
        switch self {
        case .standInEnded:
            Log.crypto.notice("a homeserver answer carried a readable Date header; the server's clock replaces this Mac's")
        case .farOff(let minutes, let serverAhead):
            if serverAhead {
                Log.crypto.notice("the homeserver's clock is \(minutes, privacy: .public) min ahead of this Mac's; the server's is used")
            } else {
                Log.crypto.notice("the homeserver's clock is \(minutes, privacy: .public) min behind this Mac's; the server's is used")
            }
        }
    }
}

/// The newest `Date` an `ObservedHomeserverClock` has seen.
private enum HomeserverObservation: Sendable {
    /// No response carried a `Date` yet.
    case none
    /// The newest instant and when, on the elapsed clock, it was observed.
    case at(ServerInstant, observedAt: Duration)
}
