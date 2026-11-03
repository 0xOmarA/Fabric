package import FabricCore

/// The token buckets of agent access 12.1, per client and class: refilled lazily from the time of the last take (no
/// timer), at most `maximumClients` clients (a full table drops the client seen longest ago, whose buckets then start
/// full). Time comes from the injected `TimeSource`, so a test advances a manual clock instead of waiting. The daily
/// quotas live in `agent.sqlite` so a restart does not reset them; this actor holds the buckets only.
package actor AccessRateLimiter {
    /// The most clients with buckets (12.2).
    package static let maximumClients = 64

    /// The clock.
    private let time: TimeSource
    /// Whether limits are lifted (`FabricHost --rate-limits lifted`, AA-B8's throughput count and report only).
    private let lifted: Bool
    /// Each client's buckets and when it last took.
    private var clients: [ClientKey: ClientBuckets] = [:]

    /// A limiter on `time`; `lifted` grants every take (never in the shipped agent).
    package init(time: TimeSource, lifted: Bool = false) {
        self.time = time
        self.lifted = lifted
    }

    /// Takes one token of `rateClass` for `client`, or answers the delay until one is back. A class with no bucket
    /// (`wait`) always grants: waits are bounded by count (12.2).
    package func take(_ rateClass: AccessRateClass, for client: ClientKey) -> RateDecision {
        guard !lifted, let limit = rateClass.bucket else {
            return .granted
        }
        let now = time.continuousNow
        var buckets = clients[client] ?? ClientBuckets(lastSeen: now, buckets: [:])
        if clients[client] == nil, clients.count >= Self.maximumClients, let oldest = clients.min(by: { $0.value.lastSeen < $1.value.lastSeen }) {
            clients[oldest.key] = nil
        }
        var bucket = buckets.buckets[rateClass] ?? TokenBucket(tokens: limit.burst, refilledAt: now)
        bucket.refill(limit, now: now)
        let decision: RateDecision
        if bucket.tokens > 0 {
            bucket.tokens -= 1
            decision = .granted
        } else {
            decision = .refused(retryAfter: limit.tokenInterval - bucket.refilledAt.duration(to: now))
        }
        buckets.buckets[rateClass] = bucket
        buckets.lastSeen = now
        clients[client] = buckets
        return decision
    }

    /// The number of clients holding buckets, for the bound's test (AA-T12).
    package var clientCount: Int {
        clients.count
    }
}

/// A take's answer.
package enum RateDecision: Sendable, Hashable {
    /// The token was taken.
    case granted
    /// None is left; one is back after this delay.
    case refused(retryAfter: Duration)
}

/// One client's buckets.
private struct ClientBuckets {
    /// When the client last took, for eviction.
    var lastSeen: ContinuousClock.Instant
    /// The buckets by class.
    var buckets: [AccessRateClass: TokenBucket]
}

/// One bucket: whole tokens and the instant from which the next token accrues.
private struct TokenBucket {
    /// Whole tokens left.
    var tokens: Int64
    /// The instant the partial token now accruing started.
    var refilledAt: ContinuousClock.Instant

    /// Adds every whole token that accrued since `refilledAt`, up to the burst, keeping the partial token's progress
    /// (a full bucket accrues nothing).
    mutating func refill(_ limit: BucketLimit, now: ContinuousClock.Instant) {
        guard tokens < limit.burst else {
            refilledAt = now
            return
        }
        let interval = limit.tokenInterval
        let elapsed = refilledAt.duration(to: now)
        let whole = Int64(elapsed / interval)
        guard whole > 0 else {
            return
        }
        let room = limit.burst - tokens
        if whole >= room {
            tokens = limit.burst
            refilledAt = now
        } else {
            tokens += whole
            refilledAt = refilledAt.advanced(by: interval * Int(whole))
        }
    }
}
