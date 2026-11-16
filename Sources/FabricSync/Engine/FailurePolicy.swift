internal import FabricAPI
internal import FabricCore
package import FabricStore

/// The sync-specific reading of failures on top of backbone 5.1 and 5.2 (DC 6.3 failure table; C16, C52).
///
/// Every outcome maps to a retry, a wait or a continuity loss; the only exits are the typed ones the supervisor
/// handles (ownership lost, session ended, storage unusable), so the loop has no terminal state while the session is
/// valid. Delays come from `RetryPolicy.decide`; this type only counts attempts per cause and picks the profile.
///
/// Whether the homeserver can be reached at all is not the engine's to report: the coordinator counts the
/// connection-level failures of every request to it (ES 1.3.7 `serverUnreachable`), and the account runtime shows
/// that as `offline`. The engine's own health is about the answers it gets: `serverTrouble` for answers that refuse
/// the request for the server's own reasons, attached only to the backoffs those answers cause, so a local storage
/// fault never reports the server (CR-W13-169).
struct FailurePolicy {
    /// Consecutive answers that refused the request for the server's own reasons (5xx, rate limits, a 4xx with no
    /// narrower meaning).
    private var trouble = 0
    /// Consecutive unreadable responses.
    private var unreadable = 0
    /// Consecutive rejections of the stored position.
    private var positionRejections = 0
    /// Consecutive failures of other kinds, for their backoff.
    private var other = 0
    /// Consecutive connection failures (a refusal, a reset, DNS, TLS, a connection lost before the answer) that ended
    /// before the request's first-byte deadline, however long each took (one that waited out the whole deadline is paced
    /// by it and counts as a first byte that never came): the first `immediateConnectionRetries` are retried at once, so the coordinator
    /// counts two in a row and the "Can't reach" line shows as soon as before (ES 1.3.7); from then on each waits the
    /// central policy's growing pause. Before 2026-11-16 only failures that returned within a second counted, so a server
    /// that refused or failed its certificate after a second or two got a request every second or two, for ever.
    private var connection = 0
    /// The recoveries that started the connection streak again (`retryRequested(at:)`).
    private var resets = RecoveryResets()

    /// The answer of a request, read: every counter resets.
    mutating func succeeded() {
        trouble = 0
        unreadable = 0
        positionRejections = 0
        other = 0
        connection = 0
    }

    /// A `/sync` answer arrived and its document was indexed, before any of its units commits: the server answered
    /// and accepted the position, and the connection worked, so those streaks end here. A storage fault while the
    /// response is applied then starts no streak of the server's (CR-W13-169). The unreadable streak goes on, since a
    /// later unit's part can still fail to parse, and so does `other`, which a storage fault counts for its backoff.
    mutating func answerIndexed() {
        trouble = 0
        positionRejections = 0
        connection = 0
    }

    /// The runtime asked for a retry at `now`, a reading of the engine's continuous clock (`SyncStopSwitch.retrySoon()`:
    /// the path returned or changed, the Mac woke, or the person brought Fabric forward). Returns whether it was
    /// admitted: then the connection streak starts again and a pause after connection failures ends. At most one is
    /// admitted per `RetryPolicy.attemptResetInterval` (`RecoveryResets`, the rule every retry of the app follows,
    /// backbone 4.6, attack R1-P11), so a flapping path or a person switching windows costs at most one extra request a
    /// minute and cannot hold the pause at its first step.
    mutating func retryRequested(at now: Duration) -> Bool {
        guard resets.admit(at: now) else {
            return false
        }
        connection = 0
        return true
    }

    /// The decision for a request that failed with `failure` after `elapsed`, having received bytes or not.
    mutating func network(_ failure: NetworkFailure, plan: RequestPlan, elapsed: Duration, receivedBytes: Bool, jitter: Jitter) -> FailureDecision {
        switch failure {
        case .connectivity(.networkChanged):
            return .retryNow(.connectivityRegained)
        case .connectivity where !receivedBytes && elapsed >= plan.profile.firstByteDeadline:
            /* The request waited out its whole first-byte deadline (a long poll the server never answered, a connect
               that never completed): that wait is the pace, and the next request's deadline grows, so it is asked again
               at once and not counted toward the pause (2026-11-16: counting it paused a held long poll's successor). */
            return .retryNow(.firstByteTimedOut)
        case .connectivity:
            connection += 1
            guard connection > Self.immediateConnectionRetries else {
                return .retryNow(.connectivityRegained)
            }
            return backoff(.connectivity, profile: .userVisible, counter: .connection, jitter: jitter, blocker: .offline)
        case .outcomeUnknown:
            /* A write's lost answer; `/sync` is a read, whose lost answer is `connectivity(.lostAfterSend)`
               (FailureClassifier), so this is no answer of the server's to count. */
            return backoff(.outcomeUnknown, profile: .userVisible, counter: .other, jitter: jitter, blocker: nil)
        case .serverUnavailable, .rateLimited:
            return backoff(failure.failureClass ?? .serverTransient, profile: .userVisible, counter: .trouble, jitter: jitter, blocker: nil)
        case .rejected(let kind, let status):
            return rejected(kind, status: status, plan: plan, jitter: jitter)
        case .protocolViolation:
            return unreadableResponse(jitter: jitter)
        case .authentication(let reason):
            switch reason.failureClass {
            case .sessionEnded: return .exit(.sessionEnded)
            case .credentialsRejected:
                return backoff(.credentialsRejected, profile: .mustSucceed, counter: .other, jitter: jitter, blocker: .credentials(.refreshing))
            default:
                return backoff(.needsUser, profile: .maintenance, counter: .other, jitter: jitter, blocker: .credentials(.userActionRequired))
            }
        case .interactiveAuthRequired:
            return backoff(.needsUser, profile: .maintenance, counter: .other, jitter: jitter, blocker: .credentials(.userActionRequired))
        case .cancelled:
            return .retryNow(.cancelled)
        case .localFault:
            return backoff(.localFault, profile: .mustSucceed, counter: .other, jitter: jitter, blocker: nil)
        }
    }

    /// The decision for a response whose document could not be read: retry with backoff, and after five identical
    /// failures report `unreadableResponses` while retrying at the maintenance cap (backbone 2.7).
    mutating func unreadableResponse(jitter: Jitter) -> FailureDecision {
        unreadable += 1
        let delay = RetryPolicy.backoff(profile: .maintenance, attempt: Self.attempt(unreadable), jitter: jitter)
        return .backoff(delay, cause: .unreadable(consecutive: unreadable), blocker: nil, health: unreadable >= Self.unreadableLimit ? .unreadableResponses : nil)
    }

    /// The decision for a transaction that failed with `failure` outside every room savepoint.
    mutating func storage(_ failure: StoreFailure, jitter: Jitter) -> FailureDecision {
        switch failure {
        case .positionMoved:
            return .reread
        case .fenced:
            return .exit(.ownershipLost)
        case .diskFull:
            return backoff(.storageFull, profile: .mustSucceed, counter: .other, jitter: jitter, blocker: .storage(.full))
        case .io, .busy, .sealingKeyUnavailable, .corruptProjection:
            return backoff(.storageTransient, profile: .mustSucceed, counter: .other, jitter: jitter, blocker: .storage(.unavailable))
        case .corrupt, .schemaTooNew:
            return .exit(.storageUnavailable(failure))
        case .constraint, .corruptRow, .projectionOrder:
            return backoff(.localFault, profile: .mustSucceed, counter: .other, jitter: jitter, blocker: nil)
        }
    }

    /// A definitive rejection: the stored position three times in a row is a continuity loss; a resource limit
    /// blocks under the maintenance profile; anything else (a proxy's 404 or 405 without a Matrix body included) is
    /// retried as server trouble, never terminal (C52, server report mode 5).
    private mutating func rejected(_ kind: MatrixErrorKind, status: Int, plan: RequestPlan, jitter: Jitter) -> FailureDecision {
        let positionRefused: Bool =
            switch kind {
            case .unknownPos: true
            case .invalidParam, .unknown: plan.planned.since != nil
            default: false
            }
        if positionRefused {
            positionRejections += 1
            guard positionRejections >= Self.positionRejectionLimit else {
                return backoff(.permanent, profile: .userVisible, counter: .other, jitter: jitter, blocker: nil)
            }
            positionRejections = 0
            return .continuityLoss
        }
        if case .resourceLimitExceeded(let limit) = kind {
            return backoff(.permanent, profile: .maintenance, counter: .other, jitter: jitter, blocker: .resourceLimit, health: .resourceLimited(limit))
        }
        return backoff(.serverTransient, profile: .userVisible, counter: .trouble, jitter: jitter, blocker: nil)
    }

    /// A backoff under `profile`, counting the attempt in `counter`. Only a `trouble` attempt reports
    /// `serverTrouble`, from the third in a row: a backoff of another kind (storage, credentials, a failing connection)
    /// says nothing about the server's answers, so it carries no health but its own (before CR-W13-169 every backoff
    /// carried the server's once its streak had reached three, so a storage fault after the server answered again
    /// reported it once more).
    private mutating func backoff(
        _ failure: FailureClass, profile: RetryProfile, counter: FailureCounter, jitter: Jitter, blocker: SyncBlocker?, health: SyncHealth? = nil
    ) -> FailureDecision {
        let count: Int
        let reported: SyncHealth?
        switch counter {
        case .trouble:
            trouble += 1
            count = trouble
            reported = health ?? (trouble >= Self.troubleLimit ? .serverTrouble : nil)
        case .connection:
            count = connection - Self.immediateConnectionRetries
            reported = health
        case .other:
            other += 1
            count = other
            reported = health
        }
        let attempt = Self.attempt(count)
        let delay: Duration =
            switch RetryPolicy.decide(failure, profile: profile, attempt: attempt, idempotency: .idempotent, jitter: jitter) {
            case .retry(let after), .verifyThenRetry(let after): after
            case .waitForConnectivity, .waitForCredentials, .park, .interpretRejection, .abandonOwnership, .failAsLocalFault, .giveUp:
                RetryPolicy.backoff(profile: profile, attempt: attempt, jitter: jitter)
            }
        return .backoff(delay, cause: .failure(failure), blocker: blocker, health: reported)
    }

    /// The counted attempt of a counter (at least the first).
    private static func attempt(_ count: Int) -> RetryAttempt {
        (try? RetryAttempt(max(count, 1))) ?? .first
    }

    /// Consecutive refusing answers after which server trouble is reported.
    static let troubleLimit = 3
    /// Identical unreadable responses after which they are reported.
    static let unreadableLimit = 5
    /// Consecutive rejections of the position that make a continuity loss.
    static let positionRejectionLimit = 3
    /// Connection failures in a row that are retried at once; the next ones wait `userVisible`'s pause, 2 s doubling to
    /// 60 s.
    static let immediateConnectionRetries = 2
}

/// Which attempt counter a backoff counts in.
private enum FailureCounter {
    /// Answers that refused the request for the server's own reasons; they report `serverTrouble`.
    case trouble
    /// Connection failures past the immediate retries; counted by `connection`.
    case connection
    /// Every other kind.
    case other
}

/// What follows a failure.
enum FailureDecision: Equatable {
    /// Issue the next request at once, for this reason.
    case retryNow(ImmediateRetry)
    /// Wait, then request again; report the blocker and health meanwhile.
    case backoff(Duration, cause: BackoffCause, blocker: SyncBlocker?, health: SyncHealth?)
    /// Read the position again and request from it (a stale response was dropped).
    case reread
    /// Run the continuity-loss procedure (DC 6.8).
    case continuityLoss
    /// End the loop with a typed exit.
    case exit(SyncEngineFailure)
}

/// Why a request is issued again at once.
enum ImmediateRetry: Equatable {
    /// A network epoch, or one of the first connection failures in a row: the next request does not wait.
    case connectivityRegained
    /// The first byte did not arrive within the deadline: the same class with a longer one.
    case firstByteTimedOut
    /// The request was cancelled by someone other than this engine's stop.
    case cancelled
}

/// The typed exits of the sync engine; FabricRuntime maps them to the supervisor's `LoopExit` (backbone 6.4).
package enum SyncEngineFailure: Error, Sendable, Equatable {
    /// This process lost ownership; nothing more is written.
    case ownershipLost
    /// The session ended; work parks until sign-in on the same device.
    case sessionEnded
    /// Storage cannot be written by this build or at all.
    case storageUnavailable(StoreFailure)
    /// The engine's task was cancelled.
    case cancelled
}
