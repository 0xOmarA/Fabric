import FabricAPI
import FabricCore
internal import os

/// Coordinator retries for reads that ask for them (`CoordinatorRetry.retryRead`, ES 1.3.6): every delay
/// and every give-up comes from `RetryPolicy.decide`, with the jitter of `CoordinatorConfiguration.jitter`; side
/// effects are retried by the intent engine with the same committed bytes, and `/sync` by DC's engine.
extension RequestCoordinator {
    /// Runs `endpoint` until it succeeds, fails with a class the policy does not retry, or the caller is
    /// cancelled.
    func retrying<E: ReadEndpoint>(_ endpoint: E, request: PreparedRequest, profile: RetryProfile)
        async throws(NetworkFailure) -> Received<E.Response>
    {
        /// The attempt count the policy sees; waits for a path or credentials do not advance it.
        var counted = RetryAttempt.first
        /// The attempt number the request trace carries; every exchange advances it.
        var wireAttempt = 1
        /// The reset generation this loop last saw, so an epoch resets its count at most once per 60 s.
        var resetGeneration = attemptResetGeneration
        while true {
            do {
                return try await attempt(endpoint, request: request, attempt: wireAttempt)
            } catch {
                if resetGeneration != attemptResetGeneration {
                    counted = .first
                    resetGeneration = attemptResetGeneration
                }
                wireAttempt += 1
                counted = try await wait(after: error, scope: request.scope, profile: profile, attempt: counted)
            }
        }
    }

    /// Waits as the policy decides after `failure` and returns the attempt count for the next try; throws the
    /// failure when the policy does not retry it (a cancellation has no class and is never retried).
    private func wait(
        after failure: NetworkFailure, scope: RequestScope, profile: RetryProfile, attempt: RetryAttempt
    ) async throws(NetworkFailure) -> RetryAttempt {
        if case .connectivity(.networkChanged) = failure {
            return attempt
        }
        if case .protocolViolation = failure, attempt.ordinal >= Self.protocolViolationFaultThreshold {
            Log.network.fault("read keeps answering undecodable bodies after \(attempt.ordinal, privacy: .public) attempts")
        }
        switch failure.failureClass.map({ RetryPolicy.decide($0, profile: profile, attempt: attempt, idempotency: .idempotent, jitter: configuration.jitter.next()) }) {
        case .none:
            throw failure
        case .retry(let delay), .verifyThenRetry(let delay):
            if case .rateLimited = failure {
                return attempt
            }
            try await pause(for: delay)
            return attempt.next
        case .waitForConnectivity:
            return try await waitForConnectivity(profile: profile, attempt: attempt)
        case .waitForCredentials:
            if case .authentication(.tokenRejected(let generation, _)) = failure, case .account(let account) = scope {
                try await waitForGeneration(above: generation, of: account)
            }
            return attempt
        case .park, .interpretRejection, .abandonOwnership, .failAsLocalFault, .giveUp:
            throw failure
        }
    }

    /// `waitForConnectivity` (backbone 4.6): with the path unsatisfied the next attempt waits at the
    /// connectivity gate and is not counted; with the path satisfied (a refused or timed-out connection) it
    /// waits the backoff the policy's own formula gives this attempt, so a server that refuses connections is
    /// never retried in a hot loop.
    private func waitForConnectivity(profile: RetryProfile, attempt: RetryAttempt) async throws(NetworkFailure)
        -> RetryAttempt
    {
        switch debouncer.path.condition {
        case .unsatisfied:
            return attempt
        case .satisfied:
            try await pause(for: RetryPolicy.backoff(profile: profile, attempt: attempt, jitter: configuration.jitter.next()))
            return attempt.next
        }
    }

    /// Waits `duration` out on the coordinator's clock, so a manual clock decides when a retry goes; `.cancelled`
    /// when the caller is cancelled first. Named apart from the real-time `sleep` calls lint forbids in Sources.
    private func pause(for duration: Duration) async throws(NetworkFailure) {
        do {
            try await clock.sleep(for: duration)
        } catch {
            throw .cancelled
        }
    }

    /// Undecodable answers to one read after which a `fault` line is written (backbone 5.1).
    private static let protocolViolationFaultThreshold = 5
}
