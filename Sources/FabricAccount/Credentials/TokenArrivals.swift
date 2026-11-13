package import FabricAPI
package import FabricCore
internal import Synchronization

/// The token pairs this process received without a refresh schedule on the homeserver's clock, each with the moment
/// its answer arrived on the process's continuous clock (EI 1.10).
///
/// A pair whose answer stated a lifetime but whose issue instant on the homeserver clock is unknown (no readable `Date`
/// and no estimate yet) is stored without a schedule (`TokenSchedule.reactiveOnly`). The process that received it still
/// knows how long ago that was, on its own continuous clock, which counts sleep: its refresher refreshes the pair at half
/// the stated lifetime counted from the arrival, and counts it expired at the whole. The arrival is a reading of this
/// process's clock and means nothing in another process, so it is kept here and never stored: a refresher that reads
/// a pair this book does not hold (a relaunch, the agent taking the account over) refreshes it once at its first quiet
/// moment instead (`TokenRefresher.phase()`).
///
/// One book per process: the store creation records the sign-in's pair before the first lease reads it, and each lease's
/// refresher records the pairs it commits.
///
/// ```swift
/// arrivals.record(tokens, generation: next, for: account)
/// switch arrivals.arrival(of: account, generation: stored) { case .received(let at, let lifetime): ...; case .elsewhere: ... }
/// ```
package final class TokenArrivals: Sendable {
    /// The last pair recorded for each account.
    private let pairs = Mutex<[AccountKey: RecordedArrival]>([:])

    /// An empty book.
    package init() {}

    /// Records the pair `tokens` stored as `generation` of `account` when this process received it and it has no
    /// schedule on the homeserver's clock; any other pair only replaces what the book held for the account.
    package func record(_ tokens: IssuedTokens, generation: CredentialGeneration, for account: AccountKey) {
        pairs.withLock { pairs in
            switch (TokenSchedule(lifetime: tokens.lifetime, issuedAt: tokens.issuedAt), tokens.arrival) {
            case (.reactiveOnly, .received(let at)):
                pairs[account] = RecordedArrival(generation: generation, arrivedAt: at, lifetime: tokens.lifetime)
            case (.scheduled, _), (.reactiveOnly, .elsewhere):
                pairs[account] = nil
            }
        }
    }

    /// When the pair stored as `generation` of `account` arrived, as this process received it.
    package func arrival(of account: AccountKey, generation: CredentialGeneration) -> PairArrival {
        pairs.withLock { pairs in
            guard let recorded = pairs[account], recorded.generation == generation else {
                return .elsewhere
            }
            return .received(at: recorded.arrivedAt, lifetime: recorded.lifetime)
        }
    }
}

/// When a stored pair without a schedule on the homeserver's clock arrived.
package enum PairArrival: Sendable, Equatable {
    /// This process received it at this reading of its continuous clock, stating `lifetime`.
    case received(at: ContinuousClock.Instant, lifetime: TokenLifetime)
    /// This process did not receive it, or no longer knows when it did.
    case elsewhere
}

extension PairArrival {
    /// Where the pair stands at `now` on the continuous clock: due at once when this process did not receive it, never
    /// due when its answer stated no lifetime, otherwise due at half the stated lifetime and expired at the whole.
    func phase(at now: ContinuousClock.Instant) -> TokenPhase {
        switch self {
        case .elsewhere: .due
        case .received(let at, let lifetime): Self.phase(of: lifetime, age: at.duration(to: now))
        }
    }

    /// Where a pair of `lifetime` stands `age` after its answer arrived.
    private static func phase(of lifetime: TokenLifetime, age: Duration) -> TokenPhase {
        switch lifetime {
        case .unstated: .unscheduled
        case .limited(let whole): phase(after: age, of: whole)
        }
    }

    /// Where a pair living `whole` stands `age` after its answer arrived.
    private static func phase(after age: Duration, of whole: Duration) -> TokenPhase {
        if age >= whole {
            return .expired
        }
        if age >= whole / 2 {
            return .due
        }
        return .notYetDue(remaining: whole / 2 - age)
    }
}

/// One entry of the book.
private struct RecordedArrival: Sendable {
    /// The pair's generation.
    let generation: CredentialGeneration
    /// When its answer arrived.
    let arrivedAt: ContinuousClock.Instant
    /// The lifetime its answer stated.
    let lifetime: TokenLifetime
}
