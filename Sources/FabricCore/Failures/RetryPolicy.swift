internal import Synchronization

/// The one function that decides what follows a classified failure (backbone 4.6, B5).
///
/// The intent engine, the sync engine and the coordinator's idempotent reads all call `decide`; no other
/// code chooses a delay or gives up. It is pure: attempt counts, jitter and the profile come in, a
/// decision comes out, and a restarted engine recomputes delays from its own clock (3.7).
///
/// ```swift
/// let decision = RetryPolicy.decide(.serverTransient, profile: .userVisible, attempt: attempt,
///                                   idempotency: .idempotent, jitter: .random())
/// ```
package enum RetryPolicy {
    /// The delay when a rate-limited response names none.
    package static let defaultRateLimitDelay: Duration = .seconds(5)
    /// The longest rate-limit pause honoured.
    package static let rateLimitCap: Duration = .seconds(3_600)
    /// Attempts reset on path recovery, wake and acquisition at most once per this interval per intent,
    /// so a flapping path cannot hold backoff at its first step (attack R1-P11).
    package static let attemptResetInterval: Duration = .seconds(60)

    /// The decision for `failure` after the counted attempt `attempt` of a `profile` operation.
    package static func decide(
        _ failure: FailureClass, profile: RetryProfile, attempt: RetryAttempt, idempotency: RequestIdempotency,
        jitter: Jitter
    ) -> RetryDecision {
        switch failure {
        case .connectivity:
            return .waitForConnectivity
        case .rateLimited(let retryAfter):
            return .retry(after: min(max(retryAfter ?? defaultRateLimitDelay, .zero), rateLimitCap))
        case .outcomeUnknown, .protocolViolation:
            guard !profile.givesUp(after: attempt) else {
                return .giveUp
            }
            switch idempotency {
            case .idempotent: return .retry(after: backoff(profile: profile, attempt: attempt, jitter: jitter))
            case .requiresVerification: return .verifyThenRetry(after: backoff(profile: profile, attempt: attempt, jitter: jitter))
            }
        case .serverTransient, .storageTransient, .storageFull:
            guard !profile.givesUp(after: attempt) else {
                return .giveUp
            }
            return .retry(after: backoff(profile: profile, attempt: attempt, jitter: jitter))
        case .credentialsRejected:
            return .waitForCredentials
        case .sessionEnded:
            return .park(.sessionEnded)
        case .needsUser:
            return .park(.needsUser)
        case .permanent:
            return .interpretRejection
        case .ownershipLost:
            return .abandonOwnership
        case .storageFatal:
            return .park(.storageUnavailable)
        case .localFault:
            return .failAsLocalFault
        }
    }

    /// `jitter × min(cap, 1 s × 2^attempt)`, the formula of backbone 4.6 with `attempt` the 1-based number
    /// of the attempt that just failed, so the first retry waits up to 2 s. The exponent stops at 30 because
    /// every cap is reached long before; it keeps the shift from overflowing on a long-failing intent.
    package static func backoff(profile: RetryProfile, attempt: RetryAttempt, jitter: Jitter) -> Duration {
        let exponent = min(attempt.ordinal, 30)
        let uncapped: Duration = .seconds(Int64(1) << exponent)
        return min(profile.cap, uncapped) * jitter.factor
    }
}

/// How hard an operation keeps trying (backbone 4.6).
///
/// Where continued failure shows is the operation's own surface, not a property of the profile: a room send that gave
/// up is the "Not delivered" row with Try Again (DC 12.3), a `mustSucceed` operation's failures reach delivery health.
package enum RetryProfile: Sendable, Hashable, CaseIterable {
    /// Key shares, signature uploads, OTK uploads, receipts, server logout: cap 300 s, never gives up.
    case mustSucceed
    /// Joins, uploads, settings: cap 60 s, never gives up.
    case userVisible
    /// Room event sends and redactions on a room's lane (`sync.sendRoomEvent`, `sync.redact`): cap 60 s, gives up after
    /// 8 counted attempts, so the worst-case backoff before the give-up is 2 + 4 + 8 + 16 + 32 + 60 + 60 = 182 s and the
    /// message is marked unsent within the spec's recommended 5 minutes (`instant_messaging.md`, "Recommendations
    /// when sending messages"). Connectivity waits and rate limits are not counted, so a message waiting offline never
    /// gives up.
    case roomSend
    /// Typing, prefetch: cap 600 s, gives up after 8 attempts.
    case bestEffort
    /// Back-fill, pruning, backup upload: cap 3,600 s, never gives up.
    case maintenance

    /// The longest backoff delay.
    package var cap: Duration {
        switch self {
        case .mustSucceed: .seconds(300)
        case .userVisible, .roomSend: .seconds(60)
        case .bestEffort: .seconds(600)
        case .maintenance: .seconds(3_600)
        }
    }

    /// When the profile stops retrying transient failures.
    package var giveUp: GiveUpRule {
        switch self {
        case .mustSucceed, .userVisible, .maintenance: .never
        case .roomSend, .bestEffort: .afterAttempts(8)
        }
    }

    /// Whether `attempt` exhausted the profile.
    func givesUp(after attempt: RetryAttempt) -> Bool {
        switch giveUp {
        case .never: false
        case .afterAttempts(let limit): attempt.ordinal >= limit
        }
    }
}

/// When a profile gives up on transient failures.
package enum GiveUpRule: Sendable, Hashable {
    /// Never on transient classes.
    case never
    /// After this many counted attempts.
    case afterAttempts(Int)
}

/// What follows a failure.
package enum RetryDecision: Sendable, Hashable {
    /// Retry with the same bytes after the delay.
    case retry(after: Duration)
    /// Wait for a satisfied network path, then retry at once; attempts are not counted meanwhile.
    case waitForConnectivity
    /// After the delay, read back whether the effect exists; retry only if it does not.
    case verifyThenRetry(after: Duration)
    /// Resume when the credential generation changes (the owner refreshes once).
    case waitForCredentials
    /// Hold the work until its cause is resolved.
    case park(ParkCause)
    /// A definitive rejection: the kind's `interpret` decides between already done and failure.
    case interpretRejection
    /// This process stops; the work stays pending for the next owner.
    case abandonOwnership
    /// Fail the work and log at `fault`: a Fabric bug.
    case failAsLocalFault
    /// A profile that gives up (`bestEffort`, `roomSend`) ran out of attempts.
    case giveUp
}

/// Why work is parked by the retry policy; FabricWork maps it to its `ParkReason`.
package enum ParkCause: Sendable, Hashable {
    /// The session ended; resumes after sign-in on the same device.
    case sessionEnded
    /// The user must act (UIA, account restriction).
    case needsUser
    /// The store cannot be written.
    case storageUnavailable
}

/// The counted attempt that just failed, from 1 (backbone 4.6 `attempt`).
package struct RetryAttempt: Sendable, Hashable, Comparable {
    /// The 1-based attempt number.
    package let ordinal: Int

    /// Validates an attempt number of at least 1.
    package init(_ ordinal: Int) throws(RetryValueError) {
        guard ordinal >= 1 else {
            throw .attemptBelowOne(ordinal)
        }
        self.ordinal = ordinal
    }

    /// The first attempt.
    package static let first = RetryAttempt(validated: 1)

    /// The attempt after this one.
    package var next: RetryAttempt { RetryAttempt(validated: ordinal == Int.max ? ordinal : ordinal + 1) }

    /// Orders by number.
    package static func < (lhs: RetryAttempt, rhs: RetryAttempt) -> Bool { lhs.ordinal < rhs.ordinal }

    /// Wraps a number known to be valid.
    private init(validated ordinal: Int) {
        self.ordinal = ordinal
    }
}

/// The backoff jitter factor, uniform in (0, 1] (backbone 4.6).
package struct Jitter: Sendable, Hashable {
    /// The factor.
    package let factor: Double

    /// Validates a factor in (0, 1].
    package init(_ factor: Double) throws(RetryValueError) {
        guard factor > 0, factor <= 1 else {
            throw .jitterOutOfRange(factor)
        }
        self.factor = factor
    }

    /// No reduction: the full backoff delay.
    package static let none = Jitter(validated: 1)

    /// A uniformly random factor in (0, 1].
    package static func random() -> Jitter {
        var generator = SystemRandomNumberGenerator()
        return Jitter(validated: 1 - Double.random(in: 0..<1, using: &generator))
    }

    /// Wraps a factor known to be valid.
    private init(validated factor: Double) {
        self.factor = factor
    }
}

/// Why a retry input was refused.
package enum RetryValueError: Error, Sendable, Equatable {
    /// An attempt number below 1.
    case attemptBelowOne(Int)
    /// A jitter factor outside (0, 1].
    case jitterOutOfRange(Double)
}

/// When a loop that paces itself after failures last started its attempts again on a recovery (the network path
/// returned or changed, the Mac woke, the person brought Fabric forward): at most once per
/// `RetryPolicy.attemptResetInterval` (backbone 4.6, attack R1-P11). A recovery it admits ends the loop's pause and
/// starts its count again, so the loop tries once at once and falls back to its growing pause if that fails; one it
/// refuses changes nothing, so a burst of recoveries (a VPN flapping, a person switching windows) costs each loop at
/// most one extra try per minute.
///
/// ```swift
/// var resets = RecoveryResets()
/// if resets.admit(at: clock.elapsed()) { attempt = .first }
/// ```
package struct RecoveryResets: Sendable, Equatable {
    /// The reading of the loop's continuous clock at the last admitted recovery.
    private var last: Duration?

    /// No recovery admitted yet.
    package init() {}

    /// Whether a recovery at `now`, a reading of the loop's continuous clock, starts the attempts again; records it when
    /// it does.
    package mutating func admit(at now: Duration) -> Bool {
        if let last, now - last < RetryPolicy.attemptResetInterval {
            return false
        }
        last = now
        return true
    }
}

/// The runtime's requests that loops pacing themselves after failures try again now, counted, so a loop reads how many
/// arrived since it last looked (`current`) whatever it was doing when they came, and a recovery is never lost between
/// two reads. Each loop decides through its own `RecoveryResets` whether one starts its attempts again.
package final class RecoveryRequests: Sendable {
    /// The requests so far.
    private let count = Mutex(0)
    /// Notified at every request, so a loop's wait for one is a tracked wait.
    package let requested = WakeSignal()

    /// No request yet.
    package init() {}

    /// Records one request and wakes the loops waiting for one.
    package func request() {
        count.withLock { $0 += 1 }
        requested.notify()
    }

    /// The requests so far.
    package var current: Int {
        count.withLock { $0 }
    }
}
