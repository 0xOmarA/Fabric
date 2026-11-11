internal import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// The test-only command kind `fixture.access.compare` (agent access 7.4, 6.3; CR-W12-113): work that needs the user
/// after it was submitted. Its intent holds one step of 200 ms on the account's clock (`running`), then parks for the
/// user, which its registration reads as `needsUser(fixture_compare)`, a wait reason no initial kind uses, opened at
/// the parked intent and answered through the park sheet's writer (the test host's `answerParkedIntent`); once the
/// user retries, it succeeds. Registered only by `FabricHost --registrations fixtures`.
package struct FixtureCompareCommand: CommandPayload, Hashable {
    /// `fixture.access.compare`.
    package static let kind = CommandKindID("fixture.access.compare")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// A comparison.
    package init() {}

    /// Decodes `{}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard json.kind == .object else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "fixture.access.compare.object")))
        }
    }

    /// Encodes `{}`.
    package func jsonValue() -> JSONValue {
        .object(JSONObject())
    }
}

/// What a finished comparison leaves: that the user compared.
package struct FixtureCompareSuccess: KindSuccess {
    /// The user compared.
    package init() {}

    /// Decodes `{"compared": true}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard try json.decode(Bool.self, at: "compared") else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "fixture.access.compare.success")))
        }
    }

    /// Encodes `{"compared": true}`.
    package func jsonValue() -> JSONValue {
        ["compared": true]
    }
}

/// The kind's registration (agent access 6.3): class `converse`, and its park read as `needsUser(fixture_compare)`.
extension FixtureCompareCommand: RegisteredCommandPayload {
    /// That the user compared.
    package typealias Success = FixtureCompareSuccess

    /// The kind's wait reason.
    package static let comparing = WaitReasonName("fixture_compare")
    /// The park the kind's intent waits in, which the park sheet's writer answers.
    static let park = ParkReason.blockedByPolicy

    /// It acts in `converse`.
    package var actionClass: PayloadActionClass {
        .is(.converse)
    }

    /// The user is shown a fixture comparison.
    package var preview: CommandPreview {
        CommandPreview(rows: [PreviewRow(label: "Change", value: .fabric("Compare the fixture's values"))], stepLine: .none)
    }

    /// A plan, a step or a raised submission.
    package static let submission = SubmissionRule.anyContext
    /// The agent submits it.
    package static let consent = ConsentRule.agentSubmits
    /// It cannot fail on its own.
    package static let failureReasons: [KindFailureReason] = []
    /// It waits only for the user.
    package static let waits: [RegisteredWait] = []
    /// It is only withdrawn while queued.
    package static let cancelRule = CancelRule.beforeImportOnly

    /// The needs-user reason the kind's reading returns: its own wait reason at its own parked intent, answered through
    /// the park sheet's writer (4.7).
    package static let needsUser = OwnParkNeedsUser(wait: comparing, sentence: "Fabric needs you to compare the fixture's values.", answer: park)
    /// The reason the kind declares.
    package static let needsUserReasons = [RegisteredNeedsUser.ownPark(needsUser)]

    /// A parked comparison needs the user; otherwise the intent decides.
    package static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> KindReading<FixtureCompareSuccess>
    {
        guard intent.state == .parked, let command = try? CommandID(bytes: intent.id.bytes) else {
            return .followIntent
        }
        return .needsUser(needsUser.reason(opening: command))
    }

    /// A succeeded comparison: the user compared.
    package static func reading(
        afterIntentOf command: CommandID, payload: FixtureCompareCommand, after: AfterIntent, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> FinishedReading<FixtureCompareSuccess> {
        guard case .succeeded(let final) = after, final.kind == FixtureCompareKind.id else {
            return .unknown
        }
        return .succeeded(FixtureCompareSuccess())
    }

    /// Any reason as it is.
    package static func failure(of reason: TerminalReason, payload: FixtureCompareCommand, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> FailureMeaning
    {
        .shared
    }

    /// The fixed preview, which the park sheet's "Requested by" block draws.
    package static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        .preview(CommandPreview(rows: [PreviewRow(label: "Change", value: .fabric("Compare the fixture's values"))], stepLine: .none))
    }
}

/// The intent's payload: nothing beyond its step.
struct FixtureCompareState: IntentPayload {
    /// A state.
    init() {}

    /// Decodes `{}`.
    init(json: JSONView) throws(JSONDecodingError) {}

    /// Encodes `{}`.
    func jsonValue() -> JSONValue {
        .object(JSONObject())
    }
}

/// The steps of a comparison.
enum FixtureComparePhase: String, IntentStep {
    /// Holds one step on the clock while it runs.
    case hold
    /// Parks for the user.
    case ask
    /// The user retried: done.
    case compared
}

/// One step's end.
struct FixtureCompareHeld: Sendable {}

/// The intent kind of `fixture.access.compare`: `hold`, then `ask`, which parks; the user's retry reopens `ask`, which
/// the engine then rebases to `compared` (a reopened remote step counts as possibly attempted), and the run succeeds.
/// Neither remote step makes a request.
struct FixtureCompareKind: IntentKind {
    /// `fixture.access.compare`.
    static let id = IntentKindID("fixture.access.compare")
    /// The user sees it.
    static let profile = RetryProfile.userVisible
    /// Starts holding.
    static let initialStep = FixtureComparePhase.hold
    /// It parks for the user.
    static let userParking = UserParking.mayPark
    /// The independent lane, which may wait for the user.
    static let permittedLanes: Set<LaneKind> = [.independent]
    /// One encoding so far.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The account's clocks.
    let time: TimeSource

    /// `hold` and `ask` run outside a transaction; `compared` is local.
    func placement(of step: FixtureComparePhase) -> StepPlacement {
        switch step {
        case .hold, .ask: .remote(.idempotent, .response)
        case .compared: .local(.ordinary)
        }
    }

    /// Independent.
    func lane(for payload: FixtureCompareState) -> Lane {
        .independent
    }

    /// `compared` succeeds.
    func runLocal(_ step: FixtureComparePhase, _ payload: FixtureCompareState, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<FixtureComparePhase, FixtureCompareState>
    {
        .succeeded
    }

    /// `hold` waits one step on the clock; `ask` returns at once.
    func runRemote(_ step: FixtureComparePhase, _ payload: FixtureCompareState, trace: TraceID) async throws(RemoteFailure) -> FixtureCompareHeld {
        guard step == .hold else {
            return FixtureCompareHeld()
        }
        do {
            try await time.continuous.sleep(for: FixtureStepKind.stepLength)
        } catch {
            throw .classified(.ownershipLost)
        }
        return FixtureCompareHeld()
    }

    /// After `hold`, ask; asking parks for the user.
    func record(_ step: FixtureComparePhase, _ response: FixtureCompareHeld, _ payload: FixtureCompareState, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<FixtureComparePhase, FixtureCompareState>
    {
        switch step {
        case .hold: .next(.ask, payload)
        case .ask, .compared: .park(FixtureCompareCommand.park)
        }
    }

    /// Nothing is ever rejected.
    func interpret(_ rejection: ErrorCode, at step: FixtureComparePhase) -> RejectionMeaning {
        .failure
    }

    /// Nothing to read back.
    func verify(_ step: FixtureComparePhase, _ payload: FixtureCompareState, trace: TraceID) async -> VerificationOutcome<FixtureCompareHeld> {
        .absent
    }

    /// Never awaited.
    func isObserved(_ step: FixtureComparePhase, _ payload: FixtureCompareState, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> ObservationState
    {
        .observed
    }

    /// A held step is held again; an `ask` reopened by the user's retry goes on to `compared`.
    func resumption(of step: FixtureComparePhase) -> Resumption<FixtureComparePhase> {
        switch step {
        case .hold, .compared: .resendCommittedBytes
        case .ask: .rebaseFrom(.compared)
        }
    }

    /// No step commits a request's bytes.
    func editability(at step: FixtureComparePhase) -> Editability {
        .inPlace
    }
}

/// Imports a `fixture.access.compare` command as one intent of its kind.
struct FixtureCompareHandler: CommandHandler {
    /// The command.
    typealias Payload = FixtureCompareCommand

    /// Creates the intent.
    let creator: IntentCreator

    /// One intent.
    func handle(_ command: ImportedCommand<FixtureCompareCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        _ = try creator.insert(NewIntent<FixtureCompareKind>(command: command.context, payload: FixtureCompareState()), in: &txn)
    }
}
