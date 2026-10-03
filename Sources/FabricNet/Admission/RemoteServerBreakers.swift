package import FabricCore
internal import Synchronization
internal import os

/// One circuit breaker per remote server (ES 1.3.5, backbone 4.6, C51, C75).
///
/// Three consecutive `.connectivity`, `.serverUnavailable` or `.outcomeUnknown` failures of requests that
/// depend on a server open its breaker for 30 s × 2^level (at most 1 h); when the period ends one probe is
/// admitted, whose success closes the breaker and whose failure reopens it one level higher; a network epoch
/// moves every open breaker to half-open. The coordinator asks before every request with a
/// `RemoteDependency.remoteServer`, and EI asks `admission(for:)` before putting a server's users into a
/// `/keys/query` or `/keys/claim` batch and reports the per-server `failures` through `record(_:)`, so a dead
/// server never turns key queries into a loop.
///
/// A `Mutex`-guarded class rather than actor state: EI calls it synchronously while it builds a batch, and
/// the coordinator records outcomes from wherever classification runs.
///
/// ```swift
/// switch coordinator.breakers.admission(for: server) {
/// case .admitted, .probe: include(server)
/// case .blocked: skip(server)
/// }
/// ```
package final class RemoteServerBreakers: Sendable {
    /// Breaker state per server.
    private let states = Mutex<[ServerName: BreakerEntry]>([:])
    /// The coordinator's clock.
    private let clock: NetClock

    /// Consecutive failures that open a closed breaker.
    package static let failuresToOpen = 3
    /// The open period at level 0.
    package static let basePeriod: Duration = .seconds(30)
    /// The longest open period.
    package static let maximumPeriod: Duration = .seconds(3_600)

    /// Breakers on `clock`, every one closed.
    package init(clock: NetClock) {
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
    package func record(_ outcome: RemoteServerOutcome) {
        let now = clock.now
        let opened = states.withLock { states -> BreakerOpening? in
            let current = states[outcome.server]?.state ?? .closed(consecutiveFailures: 0)
            let next = Self.transition(current, on: outcome.result, now: now)
            states[outcome.server] = BreakerEntry(state: next, probeDeadline: nil)
            guard case .open(let until, let level) = next, !Self.isOpen(current) else {
                return nil
            }
            return BreakerOpening(period: now.duration(to: until), level: level)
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

    /// The next state of a breaker after a result.
    private static func transition(_ state: BreakerState, on result: RemoteResult, now: NetInstant) -> BreakerState {
        switch (state, result) {
        case (_, .succeeded):
            return .closed(consecutiveFailures: 0)
        case (.closed(let failures), .failed):
            let count = failures + 1
            return count >= failuresToOpen ? .open(until: now.advanced(by: period(level: 0)), level: 0) : .closed(consecutiveFailures: count)
        case (.halfOpen(let level), .failed), (.open(_, let level), .failed):
            let next = min(level + 1, 16)
            return .open(until: now.advanced(by: period(level: next)), level: next)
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
    case open(until: NetInstant, level: Int)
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
    case blocked(until: NetInstant)
}

/// The outcome of a request that depended on a remote server.
package struct RemoteServerOutcome: Sendable, Hashable {
    /// The server.
    package let server: ServerName
    /// What happened.
    package let result: RemoteResult

    /// An outcome for `server`.
    package init(server: ServerName, result: RemoteResult) {
        self.server = server
        self.result = result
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
    let probeDeadline: NetInstant?
}

/// The facts of a breaker that just opened, for its log line.
private struct BreakerOpening {
    /// How long it stays open.
    let period: Duration
    /// The level it opened at.
    let level: Int
}
