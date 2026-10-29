package import FabricCore
internal import Synchronization
internal import os

/// One circuit breaker per remote server (ES 1.3.5, backbone 4.6, C51, C75).
///
/// Three consecutive `.connectivity`, `.serverUnavailable` or `.outcomeUnknown` failures of requests that
/// depend on a server open its breaker for 30 s × 2^level (at most 1 h); when the period ends one probe is
/// admitted, whose success closes the breaker and whose failure reopens it one level higher; a network epoch
/// moves every open breaker to half-open. Only the probe's failure moves the level: requests admitted while
/// the breaker was closed that fail after it opened are late news of the same outage and change nothing,
/// which is why every outcome carries the `BreakerPass` its request was admitted with. The coordinator asks
/// before every request with a `RemoteDependency.remoteServer` and records once per wire exchange, and EI
/// asks `admission(for:)` before putting a server's users into a `/keys/query` or `/keys/claim` batch and
/// reports the per-server `failures` through `record(_:)` with the admission's `pass`, so a dead server
/// never turns key queries into a loop.
///
/// A `Mutex`-guarded class rather than actor state: EI calls it synchronously while it builds a batch, and
/// the coordinator records outcomes from wherever classification runs.
///
/// ```swift
/// let admission = coordinator.breakers.admission(for: server)
/// if let pass = admission.pass {
///     let failed = try await queryKeys(including: server)
///     coordinator.breakers.record(RemoteServerOutcome(server: server, result: failed ? .failed : .succeeded, pass: pass))
/// }
/// ```
package final class RemoteServerBreakers: Sendable {
    /// Breaker state per server.
    private let states = Mutex<[ServerName: BreakerEntry]>([:])
    /// The coordinator's clock.
    private let clock: OpenedClock

    /// Consecutive failures that open a closed breaker.
    package static let failuresToOpen = 3
    /// The open period at level 0.
    package static let basePeriod: Duration = .seconds(30)
    /// The longest open period.
    package static let maximumPeriod: Duration = .seconds(3_600)

    /// Breakers on `clock`, every one closed.
    package init(clock: OpenedClock) {
        self.clock = clock
    }

    /// Whether a request depending on `server` may go now: closed breakers admit, an expired open breaker
    /// admits exactly one probe (and becomes half-open), a half-open one blocks everyone but its probe. A
    /// probe that reports nothing within the base period (its caller was cancelled) is replaced by a new one,
    /// so a lost probe never closes the server off for good.
    package func admission(for server: ServerName) -> BreakerAdmission {
        let now = clock.now
        return states.withLock { states in
            let entry = states[server] ?? BreakerEntry(state: .closed(consecutiveFailures: 0), probeDeadline: nil)
            switch entry.state {
            case .closed:
                return .admitted
            case .open(let until, let level):
                guard now >= until else {
                    return .blocked(until: until)
                }
                states[server] = BreakerEntry(state: .halfOpen(level: level), probeDeadline: now.advanced(by: Self.basePeriod))
                return .probe
            case .halfOpen(let level):
                if let deadline = entry.probeDeadline, now < deadline {
                    return .blocked(until: deadline)
                }
                states[server] = BreakerEntry(state: .halfOpen(level: level), probeDeadline: now.advanced(by: Self.basePeriod))
                return .probe
            }
        }
    }

    /// Records the outcome of a request (or of a server's entry in a key batch) that depended on a server.
    ///
    /// A failure of a request that was not the probe leaves an open or half-open breaker as it is (its
    /// probe deadline included); a success from any request closes it.
    package func record(_ outcome: RemoteServerOutcome) {
        let now = clock.now
        let opened = states.withLock { states -> BreakerOpening? in
            let current = states[outcome.server]?.state ?? .closed(consecutiveFailures: 0)
            switch Self.transition(current, on: outcome.result, pass: outcome.pass, now: now) {
            case .unchanged:
                return nil
            case .moved(let next):
                states[outcome.server] = BreakerEntry(state: next, probeDeadline: nil)
                guard case .open(let until, let level) = next, !Self.isOpen(current) else {
                    return nil
                }
                return BreakerOpening(period: now.duration(to: until), level: level)
            }
        }
        if let opened {
            Signposts.emit(.netBreakerOpened)
            Log.network.notice(
                "breaker opened for \(outcome.server.rawValue, privacy: .private(mask: .hash)) at level \(opened.level, privacy: .public) for \(opened.period.description, privacy: .public)"
            )
        }
    }

    /// A network epoch: every open breaker becomes half-open, so the next request probes at once on the new
    /// path (ES 1.3.7).
    package func networkEpochAdvanced() {
        states.withLock { states in
            for (server, entry) in states {
                if case .open(_, let level) = entry.state {
                    states[server] = BreakerEntry(state: .halfOpen(level: level), probeDeadline: nil)
                }
            }
        }
    }

    /// The state of `server`'s breaker, for tests and health.
    package func state(of server: ServerName) -> BreakerState {
        states.withLock { $0[server]?.state ?? .closed(consecutiveFailures: 0) }
    }

    /// What a result does to a breaker. In an open breaker even a probe's failure changes nothing: the
    /// breaker already reopened, so the failure comes from a probe that was given up as lost and replaced.
    private static func transition(
        _ state: BreakerState, on result: RemoteResult, pass: BreakerPass, now: ClockReading
    ) -> BreakerTransition {
        switch (state, result, pass) {
        case (_, .succeeded, _):
            return .moved(.closed(consecutiveFailures: 0))
        case (.closed(let failures), .failed, _):
            let count = failures + 1
            return .moved(
                count >= failuresToOpen
                    ? .open(until: now.advanced(by: period(level: 0)), level: 0) : .closed(consecutiveFailures: count))
        case (.halfOpen(let level), .failed, .probe):
            let next = min(level + 1, 16)
            return .moved(.open(until: now.advanced(by: period(level: next)), level: next))
        case (.halfOpen, .failed, .regular), (.open, .failed, .regular), (.open, .failed, .probe):
            return .unchanged
        }
    }

    /// 30 s × 2^level, capped at 1 h; the exponent stops at 16 so the shift never overflows.
    private static func period(level: Int) -> Duration {
        min(maximumPeriod, basePeriod * (1 << min(max(level, 0), 16)))
    }

    /// Whether a state is open.
    private static func isOpen(_ state: BreakerState) -> Bool {
        if case .open = state {
            return true
        }
        return false
    }
}

/// One remote server's breaker state (ES 1.3.5), on the coordinator's clock.
package enum BreakerState: Sendable, Equatable {
    /// Requests flow; consecutive failures so far.
    case closed(consecutiveFailures: Int)
    /// Requests wait until the instant; `level` sets the next open period (30 s × 2^level, max 1 h).
    case open(until: ClockReading, level: Int)
    /// One probe request is admitted; its outcome closes or reopens at level + 1.
    case halfOpen(level: Int)
}

/// The admission answer for one request or batch entry.
package enum BreakerAdmission: Sendable, Equatable {
    /// Proceed.
    case admitted
    /// Proceed as the single probe; report its outcome.
    case probe
    /// Wait until the instant (cancellable), then ask again; a batch leaves the server's users out.
    case blocked(until: ClockReading)
}

extension BreakerAdmission {
    /// The pass to report with the outcome of what this admission let through; `nil` when it blocked, so
    /// there is nothing to report.
    package var pass: BreakerPass? {
        switch self {
        case .admitted: .regular
        case .probe: .probe
        case .blocked: nil
        }
    }
}

/// How a request got past its server's breaker, reported back with its outcome so the breaker can tell
/// the probe's verdict from the late failures of requests admitted before it opened (ES 1.3.5).
package enum BreakerPass: Sendable, Hashable {
    /// Admitted by a closed breaker; its failure counts towards opening, never towards the level.
    case regular
    /// Admitted as the single probe of an expired open breaker; its failure reopens one level higher.
    case probe
}

/// The outcome of a request that depended on a remote server.
package struct RemoteServerOutcome: Sendable, Hashable {
    /// The server.
    package let server: ServerName
    /// What happened.
    package let result: RemoteResult
    /// How the request was admitted; only a probe's failure reopens an open breaker at a higher level.
    package let pass: BreakerPass

    /// An outcome for `server` of a request admitted with `pass` (the `BreakerAdmission.pass` it received).
    package init(server: ServerName, result: RemoteResult, pass: BreakerPass) {
        self.server = server
        self.result = result
        self.pass = pass
    }
}

/// Whether a remote server answered.
package enum RemoteResult: Sendable, Hashable {
    /// It answered (any definitive answer proves it is alive).
    case succeeded
    /// It did not: connectivity, 5xx, outcome unknown, or a `failures` entry of a key batch.
    case failed
}

/// A breaker with the deadline of its outstanding probe, if one was admitted.
private struct BreakerEntry: Sendable {
    /// The breaker state.
    let state: BreakerState
    /// When a half-open breaker's admitted probe counts as lost; `nil` when no probe is outstanding.
    let probeDeadline: ClockReading?
}

/// What one recorded result does to a breaker.
private enum BreakerTransition {
    /// The breaker stays exactly as it is, outstanding probe included.
    case unchanged
    /// The breaker takes this state, and any outstanding probe is settled.
    case moved(BreakerState)
}

/// The facts of a breaker that just opened, for its log line.
private struct BreakerOpening {
    /// How long it stays open.
    let period: Duration
    /// The level it opened at.
    let level: Int
}
