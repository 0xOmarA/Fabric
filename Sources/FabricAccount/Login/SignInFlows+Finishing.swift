internal import FabricAPI
internal import FabricCore
internal import os

/// Where a browser sign-in stands after the browser handed back, for the page's status line.
nonisolated package enum SignInFinishStep: Sendable, Equatable {
    /// The finishing requests run: the login token's exchange, or the code's exchange and the identity check.
    case finishing
    /// One of them failed for a reason that can pass (no connection, a timeout, a 5xx, the server's limit) and goes
    /// again after the app's growing pause.
    case retrying
}

/// Is told how the finishing of a browser sign-in goes: the sign-in page's status line.
nonisolated package protocol SignInFinishObserver: Sendable {
    /// The finishing is now at `step`.
    func finishing(_ step: SignInFinishStep) async
}

/// Whose device a session belongs to while a check (OAuth's `whoami`, the continuity check's `/keys/query`) has not
/// confirmed it, which decides how long the check is tried and whether an unconfirmed session may be ended.
///
/// The rule (the lead's decision of 2026-11-16, audits once-and-order-4 A-4 and -5 G-1): a failure that can pass never
/// logs anything out. Only an answer that proves the session belongs to another account or another device ends it.
nonisolated package enum CheckedDevice: Sendable, Equatable {
    /// A device this sign-in has just made: the check is tried a few times within the token's life, and tokens it could
    /// not confirm are revoked, so no device nobody uses stays at the server.
    case new
    /// The account's own device (Sign In Again, a guest's upgrade): the session is never ended unless an answer proves it
    /// belongs to another account or device; a check that cannot be made leaves the tokens unused, and the device and its
    /// keys stay as they are.
    case own(CheckPatience)
}

/// How long a check of the account's own device is tried.
nonisolated package enum CheckPatience: Sendable, Equatable {
    /// Until it is answered, a final answer comes or the person cancels: a page shows that it is checking.
    case untilAnswered
    /// A few times within a minute (`finishingTries`, `finishingWindow`): nobody may be watching (a guest's upgrade and
    /// its recovery at launch), and the journal tries again later.
    case bounded
}

/// An observer that shows nothing: re-authentication, the device grant and callers without a page.
nonisolated package struct SilentFinish: SignInFinishObserver {
    /// The observer.
    package init() {}

    /// Shows nothing.
    package func finishing(_ step: SignInFinishStep) async {}
}

/// The finishing requests of a browser sign-in (EI 1.9, ES 1.4.3): after the person signed in at the identity provider
/// and the browser handed back, a login token or an authorisation code is exchanged, and an OAuth token is checked with
/// `whoami`. A request that fails for a reason that can pass goes again on the app's own growing pause
/// (`RetryPolicy.decide` with the `userVisible` profile, backbone 4.6), a few times and only while the token or code
/// can still be used (`finishingWindow`), so a Wi-Fi change as the browser hands back or a 502 of the server's proxy does
/// not send the person through the browser again. An answer that is final (the token refused, any other 4xx) ends at
/// once. Every pause is on the executor's clock and ends with the caller's cancellation, so Cancel works at every point.
extension SignInFlows {
    /// How long the finishing requests are tried from the browser's return: well inside the life of a login token
    /// (Synapse's is two minutes) and of an authorisation code (RFC 6749 4.1.2: at most ten minutes).
    static let finishingWindow: Duration = .seconds(60)

    /// The most times one finishing request is sent, the first included: with the profile's 2, 4, 8 and 16 s the
    /// last goes about 30 s after the first.
    static let finishingTries = 5

    /// The deadline of finishing requests that start now.
    func finishingDeadline() -> ClockReading {
        clock.now.advanced(by: Self.finishingWindow)
    }

    /// `request`'s answer, sent again after each failure that can pass while tries are left (`tries`, none for no limit)
    /// and the next try starts before `deadline` (none for no limit); `observer` hears `.retrying` before each pause and
    /// `.finishing` once a request answered after one. Throws the last failure, or `.cancelled` when the caller is
    /// cancelled during a pause. Without a limit the pause grows to the profile's cap (60 s) and the request goes on
    /// until it is answered, a final answer comes, or the caller is cancelled.
    func finishing<Value>(
        until deadline: ClockReading?, tries: Int? = finishingTries, observer: any SignInFinishObserver,
        _ request: () async throws(NetworkFailure) -> Value
    ) async throws(NetworkFailure) -> Value {
        var attempt = RetryAttempt.first
        var retried = false
        while true {
            do throws(NetworkFailure) {
                let value = try await request()
                if retried {
                    await observer.finishing(.finishing)
                }
                return value
            } catch {
                guard tries.map({ attempt.ordinal < $0 }) ?? true, let pause = Self.pause(after: error, attempt: attempt, jitter: jitter.next()),
                    deadline.map({ clock.now.advanced(by: pause) < $0 }) ?? true
                else {
                    throw error
                }
                Log.identity.notice(
                    "a request finishing a browser sign-in failed (\(cases: error.failureClass)); try \(attempt.ordinal + 1, privacy: .public) follows")
                retried = true
                await observer.finishing(.retrying)
                if pause > .zero {
                    do throws(CancellationError) {
                        try await clock.sleep(for: pause)
                    } catch {
                        throw .cancelled
                    }
                }
                try Self.checkCancellation()
                attempt = attempt.next
            }
        }
    }

    /// The pause before a finishing request that failed with `failure` at `attempt` goes again, or `nil` when the failure
    /// is final. Only failures that can pass go again: no connection or a connection lost (`waitForConnectivity`, on the
    /// profile's backoff, since the page must not wait for a path without a bound), a timeout, a 5xx, and the server's
    /// limit, which the coordinator's admission holds for the server's own wait, so no pause is added here. A refused
    /// token, any other 4xx, an untrusted certificate and an undecodable answer are final.
    static func pause(after failure: NetworkFailure, attempt: RetryAttempt, jitter: Jitter) -> Duration? {
        switch failure {
        case .connectivity(.tls(.certificateDate)), .connectivity(.tls(.certificateUntrusted)), .connectivity(.tls(.certificateInvalid)),
            .connectivity(.tls(.clientCertificateRequired)):
            return nil
        case .connectivity, .outcomeUnknown, .serverUnavailable, .rateLimited:
            break
        case .authentication, .interactiveAuthRequired, .rejected, .protocolViolation, .cancelled, .localFault:
            return nil
        }
        guard let failureClass = failure.failureClass else {
            return nil
        }
        switch RetryPolicy.decide(failureClass, profile: .userVisible, attempt: attempt, idempotency: .idempotent, jitter: jitter) {
        case .retry(let delay), .verifyThenRetry(let delay):
            if case .rateLimited = failure {
                return .zero
            }
            return delay
        case .waitForConnectivity:
            return RetryPolicy.backoff(profile: .userVisible, attempt: attempt, jitter: jitter)
        case .waitForCredentials, .park, .interpretRejection, .abandonOwnership, .failAsLocalFault, .giveUp:
            return nil
        }
    }

    /// `.cancelled` when the calling task was cancelled: a cancelled sign-in sends nothing more.
    private static func checkCancellation() throws(NetworkFailure) {
        if Task.isCancelled {
            throw .cancelled
        }
    }
}
