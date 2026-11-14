internal import FabricCore
internal import FabricStore
internal import os

/// Failure handling of `StepRunner`: one `RetryPolicy.decide` per classified failure (backbone 4.6, B5).
extension StepRunner {
    /// Applies the decision for a remote step's failure.
    ///
    /// A bare `.needsUser` class parks `accountRestricted`: every interactive-auth challenge reaches the engine as
    /// `.needsUser(.interactiveAuthRequired)` with its challenge recorded by the kind, so the class alone means the
    /// server refused the account (`M_USER_LOCKED`, `M_USER_SUSPENDED`), which parks only this intent and is
    /// reopened by `RestrictedWorkRelease` when the restriction lifts (backbone 5.1, EI 1.11).
    ///
    /// Attempts and the failure class are written in a bookkeeping transaction, together with the step to
    /// resume at (the rebase step of a `.rebaseFrom` kind, so its frozen bytes are never resent); decisions that
    /// change visible state (park, fail, success through `interpret`) are normal transactions (DC 5.3).
    func handleFailure(
        _ failure: RemoteFailure, plan: StepPlan, idempotency: RequestIdempotency, epoch: CredentialEpoch,
        then action: RetryAction
    ) async throws(StoreFailure) -> StepCompletion {
        let failureClass: FailureClass
        let notSent: Bool
        switch failure {
        case .rejected(let code):
            return try await interpret(code, plan: plan)
        case .needsUser(let reason):
            return try await settle(plan, .park(reason))
        case .classified(.permanent), .notSent(.permanent):
            return try await interpretWithoutCode(plan: plan)
        case .classified(.needsUser), .notSent(.needsUser):
            return try await settle(plan, .park(.accountRestricted))
        case .classified(let other):
            failureClass = other
            notSent = false
        case .notSent(let other):
            failureClass = other
            notSent = true
        }
        let header = plan.header
        let attempt = try Self.attempt(after: header.attempts)
        let decision = RetryPolicy.decide(
            failureClass, profile: plan.kind.behaviour.profile, attempt: attempt, idempotency: idempotency,
            jitter: jitter.next())
        let resumeStep = resumeStep(for: plan, after: action)
        Log.intents.info(
            "intent \(header.id, privacy: .public) step \(header.step, privacy: .public) failed: \(failureClass.name.rawValue, privacy: .public)")
        switch decision {
        case .retry(let delay):
            let counted: RetryAttempt? =
                switch failureClass {
                case .rateLimited: nil
                default: attempt
                }
            return try await recordAttempt(
                plan, count: counted, failure: failureClass, notSent: notSent, resumeAt: resumeStep, then: .retry(after: delay, then: action))
        case .verifyThenRetry(let delay):
            return try await recordAttempt(
                plan, count: attempt, failure: failureClass, notSent: notSent, resumeAt: header.step,
                then: .retry(after: delay, then: .verifyStep))
        case .waitForConnectivity:
            let backoff = RetryPolicy.backoff(
                profile: plan.kind.behaviour.profile, attempt: plan.localAttempt, jitter: jitter.next())
            return try await recordAttempt(
                plan, count: nil, failure: failureClass, notSent: notSent, resumeAt: resumeStep,
                then: .waitForConnectivity(backoff: backoff, then: action))
        case .waitForCredentials:
            return try await recordAttempt(
                plan, count: nil, failure: failureClass, notSent: notSent, resumeAt: resumeStep,
                then: .waitForCredentials(after: epoch, then: action))
        case .park(let cause):
            return try await settle(plan, .park(Self.reason(for: cause)))
        case .interpretRejection:
            return try await interpretWithoutCode(plan: plan)
        case .abandonOwnership:
            return .ownershipLost
        case .failAsLocalFault:
            Log.intents.fault("intent \(header.id, privacy: .public) failed with a local fault")
            return try await settle(plan, .failed(.localFault))
        case .giveUp:
            return try await settle(plan, .failed(.gaveUp))
        }
    }

    /// Applies a terminal or parking transition in a guarded transaction.
    func settle(_ plan: StepPlan, _ transition: StepTransition) async throws(StoreFailure) -> StepCompletion {
        let kind = plan.kind
        let applied = try await writeGuarded(plan) { loaded, txn throws(StoreFailure) in
            try IntentWrites.apply(transition, to: loaded, kind: kind, kinds: kinds, in: &txn)
        }
        return completion(of: applied)
    }

    /// Storage trouble during a plan: fenced stops the engine, a Fabric bug fails the intent, an unwritable
    /// store parks it, anything transient retries the plan's action after the local backoff of the plan's profile
    /// and local attempt (backbone 5.2); a failure or park that cannot be written retries the same way.
    func storeTrouble(_ failure: StoreFailure, plan: StepPlan) async -> StepCompletion {
        let header = plan.header
        let delay = RetryPolicy.backoff(
            profile: plan.kind.behaviour.profile, attempt: plan.localAttempt, jitter: jitter.next())
        let retry = StepCompletion.localRetry(after: delay, then: plan.action.localRetryAction)
        switch failure.failureClass(under: .salvageReadOnly) {
        case .ownershipLost:
            return .ownershipLost
        case .localFault:
            Log.intents.fault(
                "intent \(header.id, privacy: .public) hit a local fault: \(cases: failure)")
            return (try? await settle(plan, .failed(.localFault))) ?? retry
        case .storageFatal:
            return (try? await settle(plan, .park(.storageUnavailable))) ?? retry
        case .connectivity, .outcomeUnknown, .rateLimited, .serverTransient, .protocolViolation, .storageTransient,
            .storageFull, .credentialsRejected, .sessionEnded, .needsUser, .permanent:
            Log.intents.error(
                "intent \(header.id, privacy: .public) waits for storage: \(cases: failure)")
            return retry
        }
    }

    /// `interpret` for a permanent failure that carried no code, read as `M_UNKNOWN`.
    private func interpretWithoutCode(plan: StepPlan) async throws(StoreFailure) -> StepCompletion {
        let code: ErrorCode
        do {
            code = try ErrorCode("M_UNKNOWN")
        } catch {
            return try await settle(plan, .failed(.localFault))
        }
        return try await interpret(code, plan: plan)
    }

    /// `interpret`: an effect that already exists succeeds, anything else fails with the code.
    private func interpret(_ code: ErrorCode, plan: StepPlan) async throws(StoreFailure) -> StepCompletion {
        switch plan.kind.behaviour.interpret(code, atStep: plan.header.step) {
        case .alreadyDone: try await settle(plan, .succeeded)
        case .failure: try await settle(plan, .failed(.rejected(code)))
        }
    }

    /// Writes a failed attempt and returns the completion when the row was still as planned; `count` nil
    /// leaves the attempt count as it is (backbone 4.6: no counting while the path is unsatisfied, for a
    /// credential wait, or for a rate limit).
    private func recordAttempt(
        _ plan: StepPlan, count: RetryAttempt?, failure: FailureClass, notSent: Bool, resumeAt step: String,
        then completion: StepCompletion
    ) async throws(StoreFailure) -> StepCompletion {
        let header = plan.header
        let attempts = count.map { Int64($0.ordinal) } ?? header.attempts
        let written = try await writeGuarded(plan) { loaded, txn throws(StoreFailure) in
            try IntentWrites.recordAttempt(loaded.header, attempts: attempts, failure: failure, notSent: notSent, resumeAt: step, in: &txn)
            return AppliedTransition.entered(step: step)
        }
        return written.completion(whenApplied: completion)
    }

    /// The step a failed action resumes at: a remote step's rebase step for `.rebaseFrom` kinds, otherwise the
    /// step itself (a read-back keeps reading back at its own step).
    private func resumeStep(for plan: StepPlan, after action: RetryAction) -> String {
        let step = plan.header.step
        switch (action, plan.kind.behaviour.resumption(ofStep: step)) {
        case (.runStep, .rebaseFrom(let target)): return target
        case (.runStep, .resendCommittedBytes), (.runStep, .none), (.verifyStep, _), (.readBackObservation, _):
            return step
        }
    }

    /// The attempt a failure counts as: the first when the stored count is 0, otherwise the one after the
    /// stored count (saturating, so a count at the maximum stays at the maximum).
    ///
    /// A negative count, or one that does not fit an `Int`, is a corrupt row rather than a reason to start
    /// counting from the first attempt again, which would restart backoff and give-up counting.
    private static func attempt(after stored: Int64) throws(StoreFailure) -> RetryAttempt {
        let corrupt = StoreFailure.corruptRow(
            RowLocation(module: WorkModule.id, column: "attempts", defect: .outOfRange))
        guard let ordinal = Int(exactly: stored) else {
            throw corrupt
        }
        switch ordinal {
        case 0:
            return .first
        default:
            do {
                return try RetryAttempt(ordinal).next
            } catch {
                throw corrupt
            }
        }
    }

    /// The park reason of a policy park: `needsUser` reaches the policy only as a bare class, which is an account
    /// restriction (see `handleFailure`).
    private static func reason(for cause: ParkCause) -> ParkReason {
        switch cause {
        case .sessionEnded: .signedOut
        case .needsUser: .accountRestricted
        case .storageUnavailable: .storageUnavailable
        }
    }
}
