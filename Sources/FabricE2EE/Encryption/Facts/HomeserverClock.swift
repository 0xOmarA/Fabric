package import FabricCore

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

/// The encryption-facing view of an account's one estimate of its homeserver's clock (`ServerClockEstimate`), fed with
/// the `Date` of responses (`Received.serverDate`): the newest instant observed, advanced by the continuous time elapsed
/// since, so sleep counts as it does on the server; an earlier instant never moves the clock back, because responses
/// arrive out of order and a rotation deadline must not be postponed by a slow response.
///
/// A server behind a proxy that drops its `Date`, doubles it into a value that is no date, or garbles it never tells
/// its time. So once an answer came without a readable `Date` (`observeUndated()`) while none was ever seen, the
/// Mac's clock stands in (`HomeserverReading.macStandIn`, logged once): a send or verification the user asked for
/// goes ahead instead of waiting for a time that will not come. The stand-in never goes back, and the first readable
/// `Date` ends it. Before any answer the time stays unknown; a clock made without a Mac clock (`init(continuous:)`)
/// never stands in. The account's runtime builds it over the same estimate the token refresher reads
/// (`init(sharing:)`), so both tell one time.
///
/// ```swift
/// let clock = ObservedHomeserverClock(sharing: context.estimate)
/// if case .known(let date) = received.serverDate { clock.observe(date) } else { clock.observeUndated() }
/// ```
package final class ObservedHomeserverClock: HomeserverClock {
    /// How far the Mac's clock may be from the server's before the first `Date` is logged as far off.
    package static let farOff = ServerClockEstimate.farOff

    /// The estimate this clock reads and feeds.
    private let estimate: ServerClockEstimate

    /// A clock over an estimate of its own, measuring elapsed time on `time`'s continuous clock, with `time`'s Mac clock
    /// to stand in.
    package init(time: TimeSource) {
        estimate = ServerClockEstimate(time: time)
    }

    /// A clock measuring elapsed time on `continuous` that only ever tells the server's time: a test's or tool's.
    package init(continuous: any Clock<Duration>) {
        estimate = ServerClockEstimate(continuous: continuous)
    }

    /// A view over `estimate`, which other parts of the account read and feed too.
    package init(sharing estimate: ServerClockEstimate) {
        self.estimate = estimate
    }

    /// Records the homeserver's `Date` of a response received now.
    package func observe(_ instant: ServerInstant) {
        estimate.observe(.known(instant))
    }

    /// Records an answer received now that carried no readable `Date`: the first such answer before any `Date` makes the
    /// Mac's clock stand in.
    package func observeUndated() {
        estimate.observe(.unknown(.notReportedByServer))
    }

    /// The newest instant advanced by the time since it was observed, or the Mac's time while it stands in.
    package func now() -> Knowledge<ServerInstant> {
        estimate.now
    }

    /// The time now and which clock tells it.
    package func reading() -> HomeserverReading {
        switch estimate.reading {
        case .unknown: .unknown
        case .server(let now): .server(now)
        case .macStandIn(let now): .macStandIn(now)
        }
    }
}
