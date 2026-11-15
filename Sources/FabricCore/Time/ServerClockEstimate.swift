internal import Synchronization
internal import os

/// An account's one estimate of its homeserver's clock (backbone 3.7, EI 1.10, EI E9): the newest readable `Date`
/// header seen plus the continuous clock's time since; the Mac's clock stands in while the server's answers carry no
/// readable `Date` and none ever did.
///
/// The refresh schedule of the account's tokens, the encryption service's session ages and device-list validations, and
/// agent access's quotas all read this one clock (`ObservedHomeserverClock` is its encryption-facing view), so they
/// never disagree about the time. While a readable `Date` was seen, the Mac's wall clock is never consulted (Law 14,
/// auth report A6): a Mac whose clock is hours off still refreshes on the server's schedule. A server behind a proxy
/// that drops its `Date`, doubles it into a value that is no date, or garbles it never tells its time: once an answer
/// came without a readable `Date` while none was ever seen (`observe(_:)` with an unknown date), the Mac's clock stands
/// in (logged once), so a token issued then is scheduled as issued when its answer arrived and a send the user asked
/// for goes ahead. The stand-in is the Mac's clock as it read at that first undated answer, advanced by the continuous
/// clock since, so setting the Mac's clock forward or back afterwards moves nothing: a token is never seen due early, nor
/// held back for as long as the clock was set back. The first readable `Date` ends it. Before any answer the time is
/// unknown, and an estimate made without a Mac clock (`init(continuous:)`, a test's or tool's) never stands in. The
/// continuous clock counts sleep, so a Mac that slept through a token's whole lifetime wakes with an estimate already
/// past `expires_at`.
///
/// ```swift
/// let estimate = ServerClockEstimate(time: .system)
/// estimate.observe(received.serverDate)
/// if case .known(let now) = estimate.now { schedule.phase(at: now) }
/// ```
package final class ServerClockEstimate: Sendable {
    /// How far the Mac's clock may be from the server's before the first `Date` is logged as far off.
    package static let farOff = Duration.seconds(300)

    /// The continuous clock the elapsed time is measured on.
    private let clock: OpenedClock
    /// The Mac's clock, which stands in when the server tells no time; nil when it never does.
    private let mac: MacClock?
    /// What the estimate has seen.
    private let state = Mutex(EstimateState())

    /// An estimate that has seen no `Date` yet, measuring elapsed time on `time.continuous`, with `time`'s Mac clock to
    /// stand in.
    package init(time: TimeSource) {
        clock = .continuous(of: time)
        mac = time.mac
    }

    /// An estimate measuring elapsed time on `continuous` that only ever tells the server's time: a test's or tool's.
    package init(continuous: any Clock<Duration>) {
        clock = OpenedClock(continuous, activity: .untracked)
        mac = nil
    }

    /// Takes an answer's `Date` into account: a readable one when it is newer than the current estimate, so an answer
    /// delayed in flight never moves the estimate backwards; an answer that carried none (`notReportedByServer`, as the
    /// coordinator reports a missing or unreadable `Date`) makes the Mac's clock stand in while no `Date` was ever seen.
    /// Anything else (a request that got no answer) tells nothing.
    package func observe(_ serverDate: Knowledge<ServerInstant>) {
        let date: ServerInstant
        switch serverDate {
        case .known(let instant):
            date = instant
        case .unknown(.notReportedByServer), .confirmedAbsent:
            observeUndated()
            return
        case .unknown, .unavailable:
            return
        }
        let observedAt = clock.now
        let macNow = mac?.now()
        let notice = state.withLock { state -> EstimateNotice? in
            switch state.anchor {
            case .nothingSeen:
                state.anchor = .seen(date, at: observedAt)
                return state.standIn != nil ? .standInEnded : EstimateNotice.farOff(server: date, mac: macNow)
            case .seen(let previous, let previousAt):
                if previous.advanced(by: previousAt.duration(to: observedAt)) <= date {
                    state.anchor = .seen(date, at: observedAt)
                }
                return nil
            }
        }
        notice?.log()
    }

    /// Takes into account an answer that carried no readable `Date`: the first such answer before any `Date` makes the
    /// Mac's clock stand in.
    private func observeUndated() {
        guard let macNow = mac?.now() else {
            return
        }
        let observedAt = clock.now
        let began = state.withLock { state -> Bool in
            guard case .nothingSeen = state.anchor, state.standIn == nil else {
                return false
            }
            state.standIn = StandInAnchor(mac: macNow, at: observedAt)
            return true
        }
        if began {
            EstimateNotice.standInBegan.log()
        }
    }

    /// The homeserver's time now, the Mac's while it stands in, or `unknown(.notYetLoaded)` before any answer told one.
    package var now: Knowledge<ServerInstant> {
        reading.instant.map { .known($0) } ?? .unknown(.notYetLoaded)
    }

    /// The time now and which clock tells it.
    package var reading: ServerClockReading {
        let current = clock.now
        return state.withLock { state in
            switch state.anchor {
            case .seen(let date, let at):
                return .server(date.advanced(by: at.duration(to: current)))
            case .nothingSeen:
                guard let standIn = state.standIn else {
                    return .unknown
                }
                return .macStandIn(standIn.mac.advanced(by: standIn.at.duration(to: current)))
            }
        }
    }
}

/// The time an estimate tells and which clock it comes from.
package enum ServerClockReading: Sendable, Equatable {
    /// No answer told a time yet.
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

/// What an estimate has seen.
private struct EstimateState {
    /// The observation the estimate extrapolates from.
    var anchor = ClockAnchor.nothingSeen
    /// Where the Mac's clock stood when the first answer without a readable `Date` came while none was seen; nil before.
    var standIn: StandInAnchor?
}

/// The Mac's clock at the first undated answer, and when on the continuous clock it was read.
private struct StandInAnchor {
    /// The Mac's clock then.
    let mac: ServerInstant
    /// The continuous clock then.
    let at: ClockReading
}

/// What the estimate extrapolates from.
private enum ClockAnchor: Sendable {
    /// No `Date` seen in this process.
    case nothingSeen
    /// The newest `Date` seen, and when on the continuous clock it was seen.
    case seen(ServerInstant, at: ClockReading)
}

/// A line the estimate logs once.
private enum EstimateNotice {
    /// The Mac's clock began standing in.
    case standInBegan
    /// A readable `Date` ended the Mac's stand-in.
    case standInEnded
    /// The first `Date` is this far from the Mac's clock; the server's is used.
    case farOffBy(minutes: Int64, serverAhead: Bool)

    /// The far-off notice of a first `Date` of `server` when the Mac read `mac`, nil within `farOff` or without a Mac clock.
    static func farOff(server: ServerInstant, mac: ServerInstant?) -> EstimateNotice? {
        guard let mac else {
            return nil
        }
        let apart = mac.duration(to: server)
        let distance = apart < .zero ? .zero - apart : apart
        guard distance > ServerClockEstimate.farOff else {
            return nil
        }
        return .farOffBy(minutes: distance.components.seconds / 60, serverAhead: apart > .zero)
    }

    /// Logs it.
    func log() {
        switch self {
        case .standInBegan:
            Log.crypto.notice("the homeserver's answers carry no readable Date header; this Mac's clock stands in for the server's time")
        case .standInEnded:
            Log.crypto.notice("a homeserver answer carried a readable Date header; the server's clock replaces this Mac's")
        case .farOffBy(let minutes, serverAhead: true):
            Log.crypto.notice("the homeserver's clock is \(minutes, privacy: .public) min ahead of this Mac's; the server's is used")
        case .farOffBy(let minutes, serverAhead: false):
            Log.crypto.notice("the homeserver's clock is \(minutes, privacy: .public) min behind this Mac's; the server's is used")
        }
    }
}
