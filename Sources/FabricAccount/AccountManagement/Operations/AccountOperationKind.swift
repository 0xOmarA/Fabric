package import FabricAPI
package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork
internal import os

/// The intent kind of one account operation (EI 1.34, ES 3.x): `send`, then `confirm` for operations confirmed
/// by a read, with a parked `awaitAuthentication` step whenever the server asks for user-interactive
/// authentication.
///
/// A 401 with UIA flows is not a failure here: `send` returns the challenge as its response, and the recording
/// transaction stores it in the payload (`InteractiveAuthProgress`) before anything else happens. An automatic
/// stage (`m.login.dummy`) goes out at once; any other parks the intent at `awaitAuthentication` with
/// `ParkReason.interactiveAuthRequired`, a local step whose payload is still editable, so the sheet's reply
/// (`account.provideInteractiveAuth`) rewrites the progress in place and reopens the intent. A kill after the
/// 401 therefore resumes at the same session, and a wrong password re-prompts with the server's rejection
/// shown, never abandoning the operation (C67). Before every attempt `send` asks the account's
/// `ServerAccountPermissions` whether the server allows the request (owner decision 15): a withheld request is never
/// sent and the intent fails `notPermittedByServer`; a fact that could not be read fails the step as its read failed,
/// so the engine retries it under the kind's policy. Interactive operations use `.serial(.accountSecurity)`, a
/// `userInteractive` lane that admits parking kinds (lint L13, attack R1-IC-02); token-only operations use it
/// too, so the user's account edits apply in the order they were made, except the profile's edits, which run in
/// `.serial(.profile)` (`AccountOperation.lane`) and so never wait behind an identity operation.
///
/// ```swift
/// let context = OperationContext(sender: coordinator, account: account, user: user, homeserver: homeserver, facts: stored)
/// try kinds.register(AccountOperationKind<DeleteDevicesOperation>(context: context))
/// ```
package struct AccountOperationKind<Operation: AccountOperation>: IntentKind {
    /// The operation's kind ID.
    package static var id: IntentKindID { Operation.kindID }
    /// The user is waiting (EI 1.34: `userVisible`).
    package static var profile: RetryProfile { .userVisible }
    /// The request goes first.
    package static var initialStep: AccountOperationStep { .send }
    /// Interactive operations may park for the user.
    package static var userParking: UserParking {
        switch Operation.authentication {
        case .interactive: .mayPark
        case .accessToken: .never
        }
    }
    /// The operation's lane only (`AccountOperation.lane`).
    package static var permittedLanes: Set<LaneKind> { [Operation.lane.kind] }
    /// One payload encoding so far.
    package static var payloadVersions: DeclaredPayloadVersions { .firstOnly }

    /// The account's coordinator, scope, user and homeserver.
    private let context: OperationContext

    /// The kind of `Operation` for one account.
    package init(context: OperationContext) {
        self.context = context
    }

    /// `send` and `confirm` are idempotent requests; `awaitAuthentication` is local.
    package func placement(of step: AccountOperationStep) -> StepPlacement {
        switch step {
        case .send, .confirm: .remote(.idempotent, .response)
        case .awaitAuthentication: .local(.ordinary)
        }
    }

    /// The operation's lane: the account-security lane, or the profile's for the profile's edits.
    package func lane(for payload: AccountOperationPayload<Operation>) -> Lane {
        .serial(Operation.lane)
    }

    /// Parks until the user's reply is in the payload, then goes back to `send`.
    package func runLocal(
        _ step: AccountOperationStep, _ payload: AccountOperationPayload<Operation>, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<AccountOperationStep, AccountOperationPayload<Operation>> {
        switch (step, payload.authentication) {
        case (.awaitAuthentication, .awaitingUser):
            return .park(.interactiveAuthRequired)
        case (.awaitAuthentication, .submitting), (.awaitAuthentication, .notStarted):
            return .next(.send, payload)
        case (.send, _), (.confirm, _):
            return .failed(.localFault)
        }
    }

    /// `send` issues the request; a UIA challenge is its response. `confirm` reads the effect back.
    package func runRemote(_ step: AccountOperationStep, _ payload: AccountOperationPayload<Operation>, trace: TraceID)
        async throws(RemoteFailure) -> AccountOperationResponse
    {
        switch step {
        case .send:
            switch await context.permissions.check(payload.operation, trace: trace) {
            case .permitted:
                break
            case .withheld(let refusal):
                return .withheld(refusal)
            case .unanswered(let failure):
                throw failure
            }
            do throws(OperationAttemptFailure) {
                try await payload.operation.attempt(auth: payload.authentication.submission, in: context, trace: trace)
            } catch {
                switch error {
                case .network(.interactiveAuthRequired(let challenge)): return .challenged(challenge)
                case .network(let failure): throw RemoteFailure(operation: failure)
                case .refused(let code): throw .rejected(code)
                case .storage: throw .classified(.storageTransient)
                }
            }
            if case .fail = CrashPoint("account.afterOperationSent").reach() {
                throw .classified(.ownershipLost)
            }
            return .accepted
        case .confirm:
            switch await payload.operation.readBack(in: context, trace: trace) {
            case .present: return .confirmed
            case .absent: return .unconfirmed
            case .indeterminate(let failure): throw .classified(failure)
            }
        case .awaitAuthentication:
            throw .classified(.localFault)
        }
    }

    /// Stores a challenge before anything else; an accepted request succeeds or goes on to its confirmation. The
    /// result is `decide`'s: the payload the engine commits carries everything, so nothing else is written here.
    package func record(
        _ step: AccountOperationStep, _ response: AccountOperationResponse, _ payload: AccountOperationPayload<Operation>,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<AccountOperationStep, AccountOperationPayload<Operation>> {
        decide(step, response, payload)
    }

    /// What `response` to `step` means for the intent, a pure function of the step, the response and the payload: a
    /// challenge is submitted again or parked for the user with its progress, an accepted request succeeds or goes on to
    /// its read-back, and a read-back that does not show the effect ends the intent `notConfirmed`: the server already
    /// took the request, so sending it again would repeat it for as long as the server's read lags (a deleted device
    /// it keeps listing), and the user is told instead. Kept apart from `record` so the decision is checked without a
    /// store.
    package func decide(
        _ step: AccountOperationStep, _ response: AccountOperationResponse, _ payload: AccountOperationPayload<Operation>
    ) -> StepResult<AccountOperationStep, AccountOperationPayload<Operation>> {
        switch (step, response) {
        case (.send, .challenged(let challenge)):
            switch payload.authentication.receiving(challenge, in: context.interactiveAuth) {
            case .submit(let progress):
                return .next(.send, payload.with(progress))
            case .askUser(let progress):
                Log.identity.notice("account operation \(Operation.kindID, privacy: .public) waits for interactive authentication")
                return .next(.awaitAuthentication, payload.with(progress))
            }
        case (.send, .withheld(let refusal)):
            Log.identity.notice(
                "account operation \(Operation.kindID, privacy: .public) withheld by the server: \(cases: refusal)")
            return .failed(.notPermittedByServer)
        case (.send, .accepted):
            switch Operation.confirmation {
            case .response: return .succeeded
            case .readBack: return .next(.confirm, payload.with(.notStarted))
            }
        case (.confirm, .confirmed):
            return .succeeded
        case (.confirm, .unconfirmed):
            Log.identity.notice("account operation \(Operation.kindID, privacy: .public) accepted but not confirmed by its read-back; not sent again")
            return .failed(.notConfirmed)
        case (.send, .confirmed), (.send, .unconfirmed), (.confirm, .accepted), (.confirm, .challenged), (.confirm, .withheld),
            (.awaitAuthentication, _):
            return .failed(.localFault)
        }
    }

    /// `M_NOT_FOUND` means what the operation says; every other rejection is a failure.
    package func interpret(_ rejection: ErrorCode, at step: AccountOperationStep) -> RejectionMeaning {
        switch rejection.rawValue {
        case "M_NOT_FOUND": Operation.notFoundMeaning
        default: .failure
        }
    }

    /// Never asked: every request is idempotent and confirmed by its response or its own step.
    package func verify(_ step: AccountOperationStep, _ payload: AccountOperationPayload<Operation>, trace: TraceID) async
        -> VerificationOutcome<AccountOperationResponse>
    {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(
        _ step: AccountOperationStep, _ payload: AccountOperationPayload<Operation>, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> ObservationState {
        .notYet
    }

    /// The committed request is resent as it is, with the `auth` it carries.
    package func resumption(of step: AccountOperationStep) -> Resumption<AccountOperationStep> {
        .resendCommittedBytes
    }

}

/// The persisted state of one account operation intent: the operation and its UIA progress.
///
/// JSON form `{"operation": {...}, "authentication": {...}}`.
package struct AccountOperationPayload<Operation: AccountOperation>: IntentPayload {
    /// The request.
    package let operation: Operation
    /// Where its user-interactive authentication stands.
    package let authentication: InteractiveAuthProgress

    /// A new operation, not yet sent.
    package init(_ operation: Operation) {
        self.init(operation: operation, authentication: .notStarted)
    }

    /// A payload of its parts.
    package init(operation: Operation, authentication: InteractiveAuthProgress) {
        self.operation = operation
        self.authentication = authentication
    }

    /// The same operation with `progress`.
    package func with(_ progress: InteractiveAuthProgress) -> AccountOperationPayload<Operation> {
        AccountOperationPayload(operation: operation, authentication: progress)
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        operation = try json.decode(Operation.self, at: "operation")
        authentication = try json.decode(InteractiveAuthProgress.self, at: "authentication")
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        ["operation": operation.jsonValue(), "authentication": authentication.jsonValue()]
    }
}

/// The steps of an account operation.
package enum AccountOperationStep: String, IntentStep {
    /// The request (remote).
    case send
    /// Parked until the user answers the UIA challenge (local).
    case awaitAuthentication
    /// The read-back of the effect (remote, read-back operations only).
    case confirm
}

/// What a remote step of an account operation got.
package enum AccountOperationResponse: Sendable, Equatable {
    /// The server accepted the request.
    case accepted
    /// The server asked for user-interactive authentication.
    case challenged(UIAChallenge)
    /// The read-back shows the effect.
    case confirmed
    /// The read-back does not show the effect: the intent ends `notConfirmed`.
    case unconfirmed
    /// The account's server withholds the request for this reason; nothing was sent.
    case withheld(ServerRefusal)
}
