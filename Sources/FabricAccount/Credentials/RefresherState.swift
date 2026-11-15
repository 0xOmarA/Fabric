internal import FabricAPI
internal import FabricCore

/// What the cache knows about the stored row.
struct KnownCredentials: Sendable {
    /// The stored generation.
    let generation: CredentialGeneration
    /// Whether the stored pair has a refresh token.
    let refresh: RefreshCapability
    /// The stored refresh state.
    let refreshState: RefreshState
    /// The stored schedule.
    let schedule: TokenSchedule

    /// The cache of a read row.
    init(_ snapshot: CredentialsSnapshot) {
        generation = snapshot.generation
        refresh = RefreshCapability(snapshot.refresh)
        refreshState = snapshot.refreshState
        schedule = snapshot.schedule
    }

    /// The cache after committing `tokens` at `generation`, idle; an answer without a refresh token keeps the
    /// capability of the token it was refreshed with (an OAuth answer may omit an unchanged one).
    init(generation: CredentialGeneration, tokens: IssuedTokens, schedule: TokenSchedule, keeping: RefreshCapability = .notRefreshable) {
        self.generation = generation
        switch tokens.refresh {
        case .issued: refresh = .refreshable
        case .notIssued: refresh = keeping
        }
        refreshState = .idle
        self.schedule = schedule
    }

    /// The same cache after the refused refresh token was forgotten (`CredentialsRecord.forgetRefreshToken`).
    func withoutRefreshToken() -> KnownCredentials {
        KnownCredentials(generation: generation, refresh: .notRefreshable, refreshState: .refused, schedule: schedule)
    }

    /// The same cache with `refresh_state = inFlight` committed.
    func markedInFlight() -> KnownCredentials {
        KnownCredentials(generation: generation, refresh: refresh, refreshState: .inFlight, schedule: schedule)
    }

    /// A cache of its parts.
    private init(generation: CredentialGeneration, refresh: RefreshCapability, refreshState: RefreshState, schedule: TokenSchedule) {
        self.generation = generation
        self.refresh = refresh
        self.refreshState = refreshState
        self.schedule = schedule
    }
}

/// Whether the stored pair can be refreshed.
enum RefreshCapability: Sendable, Equatable {
    /// It has a refresh token.
    case refreshable
    /// It has none (a legacy password login): it is re-authenticated, never refreshed.
    case notRefreshable

    /// The capability of a stored grant.
    init(_ grant: RefreshTokenGrant) {
        switch grant {
        case .issued: self = .refreshable
        case .notIssued: self = .notRefreshable
        }
    }
}

/// What started a refresh.
enum RefreshTrigger: Sendable {
    /// A request with this generation was rejected with this `soft_logout` flag.
    case rejected(CredentialGeneration, SoftLogout)
    /// The schedule says this generation is due or expired.
    case scheduled(CredentialGeneration)
    /// The stored `refresh_state = inFlight` is replayed by a new owner.
    case replay
}

/// Whether the refresher is refreshing.
enum RefreshActivity: Sendable {
    /// No refresh runs.
    case idle
    /// This refresh runs; callers join it.
    case refreshing(RefreshFlight)
    /// The owner is yielding: the refresher answers `ownershipLost`.
    case closed
}

/// Whether a rejection reported a soft logout.
enum SoftSignal: Sendable, Equatable {
    /// None for any generation this refresher saw.
    case none
    /// A rejection of this generation did.
    case seen(CredentialGeneration)
}

/// Whether the server ended the session while this refresher owned it.
enum SessionStanding: Sendable {
    /// The session is usable or merely needs a refresh.
    case open
    /// The server ended it; every later call answers the same end without a request.
    case ended(SessionEnd)
}

/// The last generation a refused request led this refresher to commit, until a request with it is accepted or a
/// proactive refresh replaces it.
enum ReactiveRefresh: Sendable, Equatable {
    /// None: the stored pair came from a sign-in, a proactive refresh or another owner.
    case none
    /// This generation was committed because a request with the one before it was refused; `refusedInARow` generations
    /// before it had been refused the same way, each before any request with it was accepted.
    case committed(CredentialGeneration, refusedInARow: Int)
}

/// The pause after a refresh that failed transiently: a growing pace on the refresher's continuous clock (EI 1.10, the
/// central retry policy's `mustSucceed` backoff without jitter, or the server's `Retry-After`), so a refresh never asks a
/// failing server faster than the pace whatever triggered it, and the stored token is used meanwhile. A network that is
/// down, a refresh cut off by its caller and every other outcome end the pause: a request waits for the network itself.
enum RefreshPace: Sendable, Equatable {
    /// No pause.
    case clear
    /// Until this reading, after this many transient failures in a row, the last one being this failure.
    case until(ClockReading, after: RetryAttempt, failure: NetworkFailure)

    /// The pace after a refresh ended with `outcome` at `now`.
    func after(_ outcome: RefreshOutcome, at now: ClockReading) -> RefreshPace {
        guard case .retryLater(let failure) = outcome, let failureClass = failure.failureClass else {
            return .clear
        }
        let attempt: RetryAttempt =
            switch self {
            case .clear: .first
            case .until(_, let previous, _): previous.next
            }
        switch RetryPolicy.decide(failureClass, profile: .mustSucceed, attempt: attempt, idempotency: .requiresVerification, jitter: .none) {
        case .retry(let delay), .verifyThenRetry(let delay):
            return .until(now.advanced(by: delay), after: attempt, failure: failure)
        case .waitForConnectivity, .waitForCredentials, .park, .giveUp, .interpretRejection, .abandonOwnership, .failAsLocalFault:
            return .clear
        }
    }
}
