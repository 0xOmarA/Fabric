package import FabricCore
package import FabricJSON
package import FabricStore

/// A kind of durable, resumable work, implemented by the subsystem that owns the work (backbone 4.3).
///
/// The engine runs a kind's steps one at a time: a local step inside a fenced transaction, a remote step as one
/// request built only from the committed payload, outside any transaction, followed by `record` in a fenced
/// transaction. Everything a kind needs to resume lives in its payload; nothing is in memory only.
///
/// Each kind declares its permitted lanes (L13), its payload versions and how to decode each version
/// (R3-INTEGRITY-10). The extension supplies the ordinary scheduling and failure policies. Kinds that can
/// repeat all their remote requests and need only their responses can adopt `ReplayableIntentKind`.
///
/// ```swift
/// struct PingKind: IndependentIntentKind, ReplayableIntentKind {
///     static let id = IntentKindID("test.ping")
///     static let profile = RetryProfile.userVisible
///     static let initialStep = PingStep.send
///     static let userParking = UserParking.never
///     static let payloadVersions = DeclaredPayloadVersions.firstOnly
///     func placement(of step: PingStep) -> StepPlacement { .remote(.idempotent, .response) }
///     // runLocal, runRemote, record
/// }
/// ```
package protocol IntentKind: Sendable {
    /// Persisted state.
    associatedtype Payload: IntentPayload
    /// Steps.
    associatedtype Step: IntentStep
    /// Responses of remote steps (an enum when steps call different endpoints).
    associatedtype Response: Sendable
    /// Stable identifier.
    static var id: IntentKindID { get }
    /// Retry profile for the central policy.
    static var profile: RetryProfile { get }
    /// The first step of a new intent.
    static var initialStep: Step { get }
    /// Whether any step of this kind can park waiting for the user (lint L13).
    static var userParking: UserParking { get }
    /// Every lane kind `lane(for:)` can return; registration refuses `.mayPark` with an automatic lane, and
    /// creating an intent whose lane is not listed is refused as a Fabric bug.
    static var permittedLanes: Set<LaneKind> { get }
    /// The payload versions this build reads and the one it writes.
    static var payloadVersions: DeclaredPayloadVersions { get }
    /// What happens to the row when the intent succeeds.
    static var succeededRetention: SucceededRetention { get }
    /// How long an intent on a lane of `kind` may wait for a connection, on the `IntentWallClock` from its creation or the
    /// person's last Send Now (`IntentBound`), before the engine holds it for the person (`ParkReason.noConnection`, DESIGN
    /// 3.12.3); `nil` waits as long as it takes. A kind with a bound on any lane is `.mayPark`.
    static func connectivityBound(on lane: LaneKind) -> ConnectivityBound?
    /// The bound of an intent on the lane `key`, for a kind whose bound depends on which document or room the lane names
    /// (a room's settings are the person's act, their private account data is not); `connectivityBound(on:)` of the key's
    /// kind otherwise.
    static func connectivityBound(onKey key: LaneKey) -> ConnectivityBound?
    /// Decodes a payload stored at `version`, one of `payloadVersions`.
    static func decodePayload(_ json: JSONView, version: PayloadVersion) throws(JSONDecodingError) -> Payload
    /// Placement of each step.
    func placement(of step: Step) -> StepPlacement
    /// Ordering scope.
    func lane(for payload: Payload) -> Lane
    /// Runs a local step inside the fenced transaction.
    func runLocal(_ step: Step, _ payload: Payload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<Step, Payload>
    /// Performs the one request of a remote step from committed payload only.
    func runRemote(_ step: Step, _ payload: Payload, trace: TraceID) async throws(RemoteFailure) -> Response
    /// Records a remote response inside a fenced transaction.
    func record(_ step: Step, _ response: Response, _ payload: Payload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<Step, Payload>
    /// Maps a definitive rejection to its meaning for this step (already done, or failure).
    func interpret(_ rejection: ErrorCode, at step: Step) -> RejectionMeaning
    /// Read-back for `.readBack` steps, for outcome-unknown non-idempotent steps and at an observation deadline.
    func verify(_ step: Step, _ payload: Payload, trace: TraceID) async -> VerificationOutcome<Response>
    /// Whether the store now shows the effect awaited by an `.observation` step.
    func isObserved(_ step: Step, _ payload: Payload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    /// Where a remote step resumes after a failed attempt, a restart or a handover (backbone 4.4).
    func resumption(of step: Step) -> Resumption<Step>
    /// Waits until every readiness condition of `step` holds: a condition that resolves without the user,
    /// such as a writable custody mirror (backbone 4.4, attack R3-INTEGRITY-11). The engine calls it before a
    /// `.freezesRequest` step and before every remote step; it writes nothing and is never a park.
    func awaitReadiness(for step: Step, _ payload: Payload) async
    /// The store changes after which an intent awaiting observation at `step` is re-checked (DC 5.4).
    func watchedChanges(for step: Step, _ payload: Payload) -> ObservationWatch
    /// Whether the payload of an intent at `step` may still be edited or cancelled in place (backbone 4.4).
    func editability(at step: Step) -> Editability
    /// The order in which this kind's due intents start when they compete for remote slots (DC 5.2, CR-W0-12),
    /// read in the engine's scheduling snapshot whenever the kind has live intents. A kind whose urgency lives
    /// outside its intent rows ranks them here (`sync.notificationGapFill` by `GapPriority`, DC 7.4), so the
    /// engine's slot limits never decide which of its intents run first by creation order.
    func startOrder(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> IntentStartOrder
    /// Who answers the definitive failure of an intent of this kind, asked inside the transaction that fails it
    /// (backbone 4.4, C54, CR-W7-9). A failed intent normally waits for the user's retry or cancel and blocks its
    /// serial lane; a kind whose work has an owner other than the user (EI's verification flows own the events
    /// DC sends for them) hands the failure to that owner in this transaction and returns `.handledByOwner`, so
    /// the intent is removed like a cancelled one and its lane moves on.
    func failing(_ payload: Payload, because reason: TerminalReason, in txn: inout WriteTransaction) throws(StoreFailure) -> FailureHandling
    /// Whether an intent whose `drop` bound passed (`ConnectivityBound.drop`) is dropped or kept, asked inside the
    /// transaction that would drop it: a typing kind keeps a stop, which means nothing wrong however late.
    func staleDisposal(_ payload: Payload, in txn: inout WriteTransaction) throws(StoreFailure) -> StaleDisposal
    /// Runs once the transaction in which `record` of `step` ended the intent (succeeded, or failed for good) has
    /// committed, and never after one that rolled back: what the intent kept outside the store (a staged file) goes
    /// here, so a refused commit never leaves a live intent without it.
    func recordedEnd(of step: Step, _ payload: Payload)
}

/// What a kind does with an intent whose `drop` bound passed.
package enum StaleDisposal: Sendable, Equatable {
    /// It is dropped: nothing of it is sent.
    case drop
    /// It is kept and goes as usual.
    case keep
}

extension IntentKind {
    /// Accept only the original encoding unless the kind declares a wider range.
    package static var payloadVersions: DeclaredPayloadVersions { .firstOnly }

    /// Treat rejections as failures unless the kind recognizes one as proof the effect already holds.
    package func interpret(_ rejection: ErrorCode, at step: Step) -> RejectionMeaning { .failure }

    /// Succeeded intents are deleted in the recording transaction unless a kind keeps them for display.
    package static var succeededRetention: SucceededRetention { .delete }

    /// No bound: the intent waits for a connection as long as it takes.
    package static func connectivityBound(on lane: LaneKind) -> ConnectivityBound? { nil }

    /// The bound of the key's kind.
    package static func connectivityBound(onKey key: LaneKey) -> ConnectivityBound? { connectivityBound(on: key.kind) }

    /// A kind with one payload encoding decodes every version with `Payload(json:)`.
    package static func decodePayload(_ json: JSONView, version: PayloadVersion) throws(JSONDecodingError) -> Payload {
        try Payload(json: json)
    }

    /// No readiness condition: the step can run as soon as the engine schedules it.
    package func awaitReadiness(for step: Step, _ payload: Payload) async {}

    /// Without a narrower declaration, every commit re-checks the observation.
    package func watchedChanges(for step: Step, _ payload: Payload) -> ObservationWatch { .everyCommit }

    /// Creation order, the engine's own.
    package func startOrder(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> IntentStartOrder { .creation }

    /// Nothing outside the store to release.
    package func recordedEnd(of step: Step, _ payload: Payload) {}

    /// A stale intent is dropped.
    package func staleDisposal(_ payload: Payload, in txn: inout WriteTransaction) throws(StoreFailure) -> StaleDisposal { .drop }

    /// The user answers: the intent stays failed with its reason until retried or cancelled (C54).
    package func failing(_ payload: Payload, because reason: TerminalReason, in txn: inout WriteTransaction) throws(StoreFailure)
        -> FailureHandling
    {
        .awaitsUser
    }

    /// By placement: an intent whose current step is local has no committed bytes of its next request yet and
    /// is edited in place; one whose current step is remote has frozen bytes that count as possibly
    /// delivered. A kind whose local steps follow an earlier remote step overrides this.
    package func editability(at step: Step) -> Editability {
        switch placement(of: step) {
        case .local: .inPlace
        case .remote: .bytesFrozen
        }
    }
}

/// An intent that never needs a serial lane. Keep this explicit so a new kind must still
/// choose how it is ordered, independently of its retry policy.
package protocol IndependentIntentKind: IntentKind {}

/// The same immutable set is checked at registration and at every enqueue.
private let independentOnly: Set<LaneKind> = [.independent]

extension IndependentIntentKind {
    /// The only lane that this kind can declare at registration.
    package static var permittedLanes: Set<LaneKind> { independentOnly }

    /// Every payload can run independently.
    package func lane(for payload: Payload) -> Lane { .independent }
}

/// An intent whose remote steps are all idempotent and confirmed by the response. Retrying the
/// committed request is safe even if the previous attempt reached the server. Kinds that need to
/// verify an effect, wait for sync or rebase before sending implement those decisions on `IntentKind`.
package protocol ReplayableIntentKind: IntentKind {}

extension ReplayableIntentKind {
    /// The engine needs no read-back before repeating an idempotent request.
    package func verify(_ step: Step, _ payload: Payload, trace: TraceID) async -> VerificationOutcome<Response> {
        .absent
    }

    /// The response confirms the step, so there is no observation to satisfy.
    package func isObserved(_ step: Step, _ payload: Payload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// Resume with the exact payload and transaction ID from the previous attempt.
    package func resumption(of step: Step) -> Resumption<Step> { .resendCommittedBytes }
}

/// Where a step runs (backbone 4.3).
package enum StepPlacement: Sendable, Hashable {
    /// Inside a fenced write transaction.
    case local(LocalStepKind)
    /// One request outside any transaction, then a recording transaction.
    case remote(RequestIdempotency, Verification)
}

/// What a local step commits (backbone 4.4).
package enum LocalStepKind: Sendable, Hashable {
    /// Ordinary local work.
    case ordinary
    /// Commits the exact bytes (and transaction ID) of the next remote step, such as `encrypt` or `freeze`:
    /// the engine runs it only when that request can be issued at once, and from its commit on the bytes
    /// count as possibly delivered, whichever process issues them (attack R2-INTEGRITY-09); only a cancel may still
    /// remove them, while the committed transmission marker proves nothing of them left (`IntentTransmission`).
    case freezesRequest
}

/// How completion of a remote step is confirmed (backbone 4.3).
package enum Verification: Sendable, Hashable {
    /// The response proves the effect (e.g. `/send` returns the event ID).
    case response
    /// A read-back must show the effect (trust uploads, shared documents).
    case readBack
    /// The effect must appear in the store through sync before the deadline,
    /// then falls back to read-back (joins, leaves, room creation, state changes, C50).
    case observation(deadline: Duration)
}

/// The result of a local step or of recording a remote response (backbone 4.3).
package enum StepResult<Step: IntentStep, Payload: IntentPayload>: Sendable {
    /// Continue; the new payload commits before the next step runs.
    case next(Step, Payload)
    /// Continue after `pause`: the new payload commits now and the next step runs once the pause has passed on the
    /// engine's clock, holding no request slot meanwhile. For work the server refused, which the kind tries again at a
    /// growing pace of its own (counted in its payload), since entering a step resets the attempts the profile's
    /// backoff grows with. The pause lives in the engine's memory: after a restart or a handover the step runs at once.
    case nextAfter(Step, Payload, pause: Duration)
    /// Wait for observation in the store of the given condition.
    case awaitObservation(Step, Payload)
    /// Done.
    case succeeded
    /// Hold the lane until the user acts.
    case park(ParkReason)
    /// Terminal failure, surfaced to the user.
    case failed(TerminalReason)
}

/// Outcome of a read-back (backbone 4.3).
package enum VerificationOutcome<Response: Sendable>: Sendable {
    /// The effect is present.
    case present(Response)
    /// The effect is absent; the remote step may be retried.
    case absent
    /// The read-back itself failed; retried under the same policy.
    case indeterminate(FailureClass)
}

/// Where an interrupted remote step resumes (backbone 4.3, 4.4).
package enum Resumption<Step: IntentStep>: Sendable, Hashable {
    /// Resend exactly the committed bytes (transaction-ID PUTs, membership POSTs, key uploads).
    case resendCommittedBytes
    /// Go back to an earlier step and rebuild the bytes from the latest server copy (shared-document
    /// PUTs, whose frozen bytes are valid only against the base they were merged with, attack R1-IC-07).
    /// The step may be an earlier check step when the kind's precondition lives there: EI 1.28 resumes
    /// its secret-storage writes from their check step, so a lost response is never resent without
    /// re-running the check (attack R2-INTEGRITY-10).
    case rebaseFrom(Step)
}

/// Whether a kind can wait for the user (backbone 4.3).
package enum UserParking: Sendable, Hashable {
    /// No step returns `.park(.interactiveAuthRequired)`, `.park(.blockedByPolicy)` or
    /// `.park(.documentNeedsAttention)`.
    case never
    /// Some step may.
    case mayPark

    /// Whether a kind of this declaration may park for `reason`. A reason that waits for the user is permitted only to a
    /// `.mayPark` kind; every other reason (a restriction, a dependency, the session, the store) is permitted to any
    /// kind, because nobody but the server, the dependency or a repair answers it. `IntentWrites` logs an undeclared
    /// park as a fault, and tests ask this, not the log, whether a park was declared.
    package func permission(for reason: ParkReason) -> ParkPermission {
        switch (self, reason.waitsForUser) {
        case (.never, true): .undeclaredUserPark
        case (.never, false), (.mayPark, _): .permitted
        }
    }
}

/// Whether a kind's `UserParking` declaration allows one of its intents to park for a reason (backbone 4.3).
package enum ParkPermission: Sendable, Hashable {
    /// The declaration allows the park.
    case permitted
    /// A kind declared `.never` parked for the user's answer: a local fault, logged when it is written.
    case undeclaredUserPark
}

/// What a definitive rejection means for a step (backbone 4.3).
package enum RejectionMeaning: Sendable, Hashable {
    /// The effect already exists (e.g. already joined); the intent succeeds.
    case alreadyDone
    /// A real failure, surfaced.
    case failure
}

/// Whether an awaited effect has appeared (backbone 4.3).
package enum ObservationState: Sendable, Hashable {
    /// Seen; the intent succeeds.
    case observed
    /// Not yet.
    case notYet
}

/// Which commits re-check an intent awaiting observation (DC 5.4).
package enum ObservationWatch: Sendable, Hashable {
    /// Commits that changed one of these input kinds at a scope covering one of these scopes; persisted as
    /// `intent_watch` rows.
    case changes([WatchedChange])
    /// Every commit.
    case everyCommit
}

/// One input kind at one scope an observation waits for.
package struct WatchedChange: Sendable, Hashable {
    /// The input kind.
    package let kind: InputKind
    /// The scope; `.account` covers every scope, `.room` every scope inside the room, and a commit marked
    /// at the account scope (a coarse record) touches every watch of its kind.
    package let scope: DirtyScope

    /// A watched change.
    package init(kind: InputKind, scope: DirtyScope) {
        self.kind = kind
        self.scope = scope
    }
}

/// Whether an intent's payload may still change in place (backbone 4.4, DC 12.7).
package enum Editability: Sendable, Hashable {
    /// No bytes of a request have been committed: an edit rewrites the payload, a cancel deletes the intent.
    case inPlace
    /// Committed request bytes exist and count as possibly delivered: the kind decides the compensating
    /// action (an `m.replace`, a redaction with consent) after the step records.
    case bytesFrozen
}

/// Who answers an intent's definitive failure (`IntentKind.failing`, CR-W7-9).
package enum FailureHandling: Sendable, Hashable {
    /// The user: the intent stays failed with its reason, visible with Retry and Cancel, and a serial lane waits
    /// behind it (C54).
    case awaitsUser
    /// The work's owner, told in the failing transaction: the intent is removed as a cancel removes it (its
    /// `mustSucceedFirst` dependents park), and so are these intents of the same work that have no frozen
    /// bytes, which the failure made pointless; its lane moves on.
    case handledByOwner(discarding: [IntentID])
}

/// How the engine orders one kind's due intents among themselves (DC 5.2, CR-W0-12). It never moves an intent
/// ahead of another kind's: the kind's intents keep the places they hold in creation order among all live
/// intents, and only which of them takes each place changes.
package enum IntentStartOrder: Sendable, Hashable {
    /// Creation order (`created_commit`, then intent ID).
    case creation
    /// These intents in this order, most urgent first. A live intent of the kind that the list leaves out has
    /// nothing the kind ranks it by (a gap fill whose work row is gone ends without a request), so it keeps
    /// creation order ahead of the listed ones; an ID listed twice counts at its first place.
    case ranked([IntentID])
}

/// What happens to a row when its intent succeeds (backbone 4.2).
package enum SucceededRetention: Sendable, Hashable {
    /// Deleted in the recording transaction.
    case delete
    /// Kept with state `succeeded` for display.
    case keepForDisplay
}
