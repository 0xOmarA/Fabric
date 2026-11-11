internal import FabricCore
package import FabricJSON
internal import FabricRuntime
package import FabricStore
package import FabricWork

/// The test-only command kind `fixture.access.step` (agent access 7.2, 7.3, 6.3; CR-W12-113): its intent holds
/// `hold_steps` local steps of 200 ms each on the account's injected clock, writes how many it held into its payload
/// (its progress), and ends `succeeded`, with the shared terminal reason `fail_with` names, or with its own registered
/// failure reason `fixture_refused`. Registered only by `FabricHost --registrations fixtures`
/// (`FixtureRegistrations`), so no production composition knows it.
///
/// A held step touches no network and sends nothing, so the intent stays editable in place at every step: the kind's
/// cancel rule (`fixture.access.cancelStep`) withdraws a held run while it holds, and a run whose owner quit mid-step
/// holds that step again under the next owner and completes once.
///
/// ```swift
/// let command = FixtureStepCommand(label: "nightly", holdSteps: 3, failWith: nil)
/// return .submit(try context.drafts.prepare(command, in: nil))
/// ```
package struct FixtureStepCommand: CommandPayload, Hashable {
    /// `fixture.access.step`.
    package static let kind = CommandKindID("fixture.access.step")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly
    /// The longest run a fixture asks for.
    package static let maximumHoldSteps: Int64 = 20

    /// A label the outcome repeats.
    package let label: String
    /// How many 200 ms steps the intent holds.
    package let holdSteps: Int64
    /// How the run ends when it does not succeed.
    package let failWith: FixtureStepEnding?

    /// A run from its parts.
    package init(label: String, holdSteps: Int64, failWith: FixtureStepEnding?) {
        self.label = label
        self.holdSteps = holdSteps
        self.failWith = failWith
    }

    /// Decodes `{"label", "hold_steps", "fail_with"?}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        label = try json.decode(String.self, at: "label")
        holdSteps = try json.decode(Int64.self, at: "hold_steps")
        guard (0...Self.maximumHoldSteps).contains(holdSteps) else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "fixture.access.step.holdSteps")))
        }
        failWith = try json["fail_with"].map { member throws(JSONDecodingError) in try FixtureStepEnding(json: member) }
    }

    /// Encodes `{"label", "hold_steps", "fail_with"?}`.
    package func jsonValue() -> JSONValue {
        var members = [
            JSONObject.Member(key: "label", value: .string(label)), JSONObject.Member(key: "hold_steps", value: .number(JSONNumber(holdSteps))),
        ]
        if let failWith {
            members.append(JSONObject.Member(key: "fail_with", value: failWith.jsonValue()))
        }
        return .object(JSONObject(members: members))
    }
}

/// How a fixture run ends when it does not succeed: a shared terminal reason, or the kind's own `fixture_refused`.
package enum FixtureStepEnding: String, Sendable, Hashable, CaseIterable {
    /// The shared `gaveUp` (wire `gave_up`).
    case gaveUp = "gave_up"
    /// The shared `preconditionFailed` (wire `precondition_failed`).
    case preconditionFailed = "precondition_failed"
    /// The shared `concurrentEditing` (wire `concurrent_editing`).
    case concurrentEditing = "concurrent_editing"
    /// The kind's registered `fixture_refused`.
    case fixtureRefused = "fixture_refused"

    /// The terminal reason the intent fails with: the kind's own reason fails as `preconditionFailed`, which its
    /// registration then reads as `fixture_refused`.
    var terminal: TerminalReason {
        switch self {
        case .gaveUp: .gaveUp
        case .preconditionFailed, .fixtureRefused: .preconditionFailed
        case .concurrentEditing: .concurrentEditing
        }
    }

    /// Decodes the wire string.
    init(json: JSONView) throws(JSONDecodingError) {
        guard let ending = FixtureStepEnding(rawValue: try json.decode(String.self)) else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "fixture.access.step.failWith")))
        }
        self = ending
    }

    /// The wire string.
    func jsonValue() -> JSONValue {
        .string(rawValue)
    }
}

/// What a succeeded fixture run leaves: its label and how many steps it held.
package struct FixtureStepSuccess: KindSuccess {
    /// The run's label.
    package let label: String
    /// The steps it held.
    package let steps: Int64

    /// A success from its parts.
    package init(label: String, steps: Int64) {
        self.label = label
        self.steps = steps
    }

    /// Decodes `{"label", "steps"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        label = try json.decode(String.self, at: "label")
        steps = try json.decode(Int64.self, at: "steps")
    }

    /// Encodes `{"label", "steps"}`.
    package func jsonValue() -> JSONValue {
        ["label": .string(label), "steps": .number(JSONNumber(steps))]
    }
}

/// The kind's registration (agent access 6.3): class `converse`, its progress from the payload, `fixture_refused`, and
/// the cancel rule `fixture.access.cancelStep`.
extension FixtureStepCommand: RegisteredCommandPayload {
    /// The run's label and steps.
    package typealias Success = FixtureStepSuccess

    /// The kind's own failure reason.
    package static let refused = KindFailureReason(code: "fixture_refused", retry: .final, sentence: "The fixture refused this run.")

    /// It acts in `converse`, a class Read and Send admits without a step.
    package var actionClass: PayloadActionClass {
        .is(.converse)
    }

    /// The user is shown a fixture run.
    package var preview: CommandPreview {
        CommandPreview(rows: [PreviewRow(label: "Change", value: .fabric("Run a fixture step"))], stepLine: .none)
    }

    /// A plan, a step or a raised submission.
    package static let submission = SubmissionRule.anyContext
    /// The agent submits it.
    package static let consent = ConsentRule.agentSubmits
    /// `fixture_refused`.
    package static let failureReasons = [refused]
    /// It never waits.
    package static let waits: [RegisteredWait] = []
    /// A held run is withdrawn by `fixture.access.cancelStep`.
    package static let cancelRule = CancelRule.command(FixtureCancelCommand.kind)

    /// Running with the steps held of the steps asked for; a run that holds none follows its intent.
    package static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> KindReading<FixtureStepSuccess>
    {
        guard case .found(let state) = try IntentRecords.payload(of: intent.id, as: FixtureStepKind.self, in: snapshot), state.hold > 0 else {
            return .followIntent
        }
        return .running(.measured(done: state.done, total: state.hold))
    }

    /// The final state's label and steps.
    package static func reading(
        afterIntentOf command: CommandID, payload: FixtureStepCommand, after: AfterIntent, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> FinishedReading<FixtureStepSuccess> {
        guard case .succeeded(let final) = after, final.kind == FixtureStepKind.id, let state = try? FixtureStepState(json: final.state.root) else {
            return .unknown
        }
        return .succeeded(FixtureStepSuccess(label: state.label, steps: state.done))
    }

    /// `fixture_refused` when the run asked for it; any other reason as it is.
    package static func failure(of reason: TerminalReason, payload: FixtureStepCommand, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> FailureMeaning
    {
        payload.failWith == .fixtureRefused && reason == .preconditionFailed ? .registered(refused) : .shared
    }

    /// The fixed preview.
    package static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        .preview(CommandPreview(rows: [PreviewRow(label: "Change", value: .fabric("Run a fixture step"))], stepLine: .none))
    }
}

/// The intent's payload: the run's label, how many steps it holds and has held, and how it ends.
struct FixtureStepState: IntentPayload {
    /// The label.
    let label: String
    /// The steps asked for.
    let hold: Int64
    /// The steps held so far.
    let done: Int64
    /// How the run ends when it does not succeed.
    let failWith: FixtureStepEnding?

    /// A state from its parts.
    init(label: String, hold: Int64, done: Int64, failWith: FixtureStepEnding?) {
        self.label = label
        self.hold = hold
        self.done = done
        self.failWith = failWith
    }

    /// Decodes `{"label", "hold", "done", "fail_with"?}`.
    init(json: JSONView) throws(JSONDecodingError) {
        label = try json.decode(String.self, at: "label")
        hold = try json.decode(Int64.self, at: "hold")
        done = try json.decode(Int64.self, at: "done")
        failWith = try json["fail_with"].map { member throws(JSONDecodingError) in try FixtureStepEnding(json: member) }
    }

    /// Encodes `{"label", "hold", "done", "fail_with"?}`.
    func jsonValue() -> JSONValue {
        var members = [
            JSONObject.Member(key: "label", value: .string(label)), JSONObject.Member(key: "hold", value: .number(JSONNumber(hold))),
            JSONObject.Member(key: "done", value: .number(JSONNumber(done))),
        ]
        if let failWith {
            members.append(JSONObject.Member(key: "fail_with", value: failWith.jsonValue()))
        }
        return .object(JSONObject(members: members))
    }

    /// The state after one more held step.
    var held: FixtureStepState {
        FixtureStepState(label: label, hold: hold, done: done + 1, failWith: failWith)
    }
}

/// The steps of a fixture run.
enum FixtureStepPhase: String, IntentStep {
    /// Chooses the first step.
    case begin
    /// Holds one step of `FixtureStepKind.stepLength` on the clock.
    case hold
    /// Ends the run.
    case finish
}

/// One held step's end.
struct FixtureStepHeld: Sendable {}

/// The intent kind of `fixture.access.step`: `begin`, `hold` as many times as asked, then `finish`. A held step is
/// placed as a remote step so the engine runs it outside a transaction, where it can wait on the clock; it makes no
/// request, and on a restart or a handover it holds its step again (its count moves only when a step is recorded).
struct FixtureStepKind: IntentKind {
    /// `fixture.access.step`.
    static let id = IntentKindID("fixture.access.step")
    /// The user sees it.
    static let profile = RetryProfile.userVisible
    /// Starts by choosing its first step.
    static let initialStep = FixtureStepPhase.begin
    /// It never waits for the user.
    static let userParking = UserParking.never
    /// The independent lane.
    static let permittedLanes: Set<LaneKind> = [.independent]
    /// One encoding so far.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly
    /// How long one held step lasts on the clock (agent access 7.2).
    static let stepLength = Duration.milliseconds(200)

    /// The account's clocks.
    let time: TimeSource

    /// `begin` and `finish` are local; `hold` waits on the clock outside a transaction.
    func placement(of step: FixtureStepPhase) -> StepPlacement {
        switch step {
        case .begin, .finish: .local(.ordinary)
        case .hold: .remote(.idempotent, .response)
        }
    }

    /// Independent.
    func lane(for payload: FixtureStepState) -> Lane {
        .independent
    }

    /// `begin` goes to its first hold, or straight to `finish`; `finish` succeeds or fails as the run asked.
    func runLocal(_ step: FixtureStepPhase, _ payload: FixtureStepState, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<FixtureStepPhase, FixtureStepState>
    {
        switch step {
        case .begin, .hold:
            return .next(payload.done < payload.hold ? .hold : .finish, payload)
        case .finish:
            guard let failWith = payload.failWith else {
                return .succeeded
            }
            return .failed(failWith.terminal)
        }
    }

    /// Holds one step on the clock; a run whose task is cancelled (its owner stopping) holds nothing and leaves the step
    /// to the next owner.
    func runRemote(_ step: FixtureStepPhase, _ payload: FixtureStepState, trace: TraceID) async throws(RemoteFailure) -> FixtureStepHeld {
        do {
            try await time.continuous.sleep(for: Self.stepLength)
        } catch {
            throw .classified(.ownershipLost)
        }
        return FixtureStepHeld()
    }

    /// Counts the held step and holds the next one, or finishes.
    func record(_ step: FixtureStepPhase, _ response: FixtureStepHeld, _ payload: FixtureStepState, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<FixtureStepPhase, FixtureStepState>
    {
        let held = payload.held
        return .next(held.done < held.hold ? .hold : .finish, held)
    }

    /// Nothing is ever rejected.
    func interpret(_ rejection: ErrorCode, at step: FixtureStepPhase) -> RejectionMeaning {
        .failure
    }

    /// A held step leaves nothing to read back.
    func verify(_ step: FixtureStepPhase, _ payload: FixtureStepState, trace: TraceID) async -> VerificationOutcome<FixtureStepHeld> {
        .absent
    }

    /// Never awaited.
    func isObserved(_ step: FixtureStepPhase, _ payload: FixtureStepState, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> ObservationState
    {
        .observed
    }

    /// A held step is held again.
    func resumption(of step: FixtureStepPhase) -> Resumption<FixtureStepPhase> {
        .resendCommittedBytes
    }

    /// No step commits a request's bytes, so a run is withdrawn in place at any step.
    func editability(at step: FixtureStepPhase) -> Editability {
        .inPlace
    }
}

/// Imports a `fixture.access.step` command as one intent of its kind.
struct FixtureStepHandler: CommandHandler {
    /// The command.
    typealias Payload = FixtureStepCommand

    /// Creates the intent.
    let creator: IntentCreator

    /// One intent, held from nothing.
    func handle(_ command: ImportedCommand<FixtureStepCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        let payload = command.payload
        _ = try creator.insert(
            NewIntent<FixtureStepKind>(
                command: command.context, payload: FixtureStepState(label: payload.label, hold: payload.holdSteps, done: 0, failWith: payload.failWith)),
            in: &txn)
    }
}

/// `fixture.access.cancelStep(target)`: the fixture kind's cancel rule (agent access 7.3). Its import withdraws the
/// target's intent in place, as the user's Cancel would; a target already finished keeps its own status.
package struct FixtureCancelCommand: CommandPayload, Hashable {
    /// `fixture.access.cancelStep`.
    package static let kind = CommandKindID("fixture.access.cancelStep")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The run to withdraw.
    package let target: CommandID

    /// A withdrawal of `target`.
    package init(target: CommandID) {
        self.target = target
    }

    /// Decodes `{"target": "<32 hex>"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        target = try WithdrawCommand(json: json).target
    }

    /// Encodes `{"target": "<32 hex>"}`.
    package func jsonValue() -> JSONValue {
        WithdrawCommand(target: target).jsonValue()
    }
}

/// The cancel kind's registration: a `.cancellation` value only the gateway's cancel route builds, applied at import.
extension FixtureCancelCommand: RegisteredCommandPayload {
    /// The withdrawn run.
    package typealias Success = WithdrawCommand.Success

    /// Only the cancel route builds it.
    package var actionClass: PayloadActionClass {
        .cancellation
    }

    /// The user is shown that a fixture run is withdrawn.
    package var preview: CommandPreview {
        CommandPreview(rows: [PreviewRow(label: "Change", value: .fabric("Withdraw a fixture step"))], stepLine: .none)
    }

    /// The cancel route.
    package static let submission = SubmissionRule.anyContext
    /// The agent submits it.
    package static let consent = ConsentRule.agentSubmits
    /// It cannot fail on its own.
    package static let failureReasons: [KindFailureReason] = []
    /// It never waits.
    package static let waits: [RegisteredWait] = []
    /// It is never cancelled.
    package static let cancelRule = CancelRule.beforeImportOnly

    /// It never becomes an intent.
    package static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> KindReading<WithdrawCommand.Success>
    {
        .followIntent
    }

    /// Applied at import: it succeeded, naming its target.
    package static func reading(
        afterIntentOf command: CommandID, payload: FixtureCancelCommand, after: AfterIntent, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> FinishedReading<WithdrawCommand.Success> {
        .succeeded(WithdrawCommand.Success(target: payload.target))
    }

    /// It never fails.
    package static func failure(of reason: TerminalReason, payload: FixtureCancelCommand, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> FailureMeaning
    {
        .shared
    }

    /// It never becomes an intent.
    package static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        .unavailable
    }
}

/// Imports a `fixture.access.cancelStep` command: the target's intent is withdrawn in place.
struct FixtureCancelHandler: CommandHandler {
    /// The command.
    typealias Payload = FixtureCancelCommand

    /// The runtime's kinds.
    let kinds: IntentKindRegistry

    /// Withdraws the target; a target already settled is left as it is.
    func handle(_ command: ImportedCommand<FixtureCancelCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        _ = try IntentControl(kinds: kinds).cancel(IntentID(command.payload.target), in: &txn)
    }
}
