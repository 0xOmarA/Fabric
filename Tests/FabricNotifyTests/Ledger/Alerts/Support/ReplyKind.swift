import FabricCore
import FabricJSON
import FabricStore
import FabricWork

/// A reply shaped like DC's room send as far as the alert sources see it: one local step on the room's lane whose
/// result the payload scripts (park with a reason, fail, or succeed), so the engine itself records the state and
/// makes the `outgoing` mark a real send makes (FabricWork's visible writes, DC 5.6).
struct ReplyKind: IntentKind {
    /// `test.reply`.
    static let id = IntentKindID("test.reply")
    /// User-visible, as room sends are.
    static let profile = RetryProfile.userVisible
    /// The one step.
    static let initialStep = ReplyStep.decide
    /// It parks on the user (the policy block and interactive auth).
    static let userParking = UserParking.mayPark
    /// Room lanes only.
    static let permittedLanes: Set<LaneKind> = [.room]
    /// One payload version.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly
    /// The code a refused reply fails with.
    static let forbidden = try! ErrorCode("M_FORBIDDEN")

    /// Local.
    func placement(of step: ReplyStep) -> StepPlacement {
        .local(.ordinary)
    }

    /// The room's lane.
    func lane(for payload: ReplyPayload) -> Lane {
        .serial(.room(payload.room))
    }

    /// The scripted outcome.
    func runLocal(_ step: ReplyStep, _ payload: ReplyPayload, in txn: inout WriteTransaction) throws(StoreFailure) -> StepResult<ReplyStep, ReplyPayload> {
        switch payload.outcome {
        case .park(let reason): .park(reason)
        case .refuse: .failed(.rejected(Self.forbidden))
        case .send: .succeeded
        }
    }

    /// Never called: the kind has no remote step.
    func runRemote(_ step: ReplyStep, _ payload: ReplyPayload, trace: TraceID) async throws(RemoteFailure) {
        throw .classified(.localFault)
    }

    /// Never called: the kind has no remote step.
    func record(_ step: ReplyStep, _ response: Void, _ payload: ReplyPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<ReplyStep, ReplyPayload>
    {
        .succeeded
    }

    /// Every rejection is a failure.
    func interpret(_ rejection: ErrorCode, at step: ReplyStep) -> RejectionMeaning {
        .failure
    }

    /// Nothing to read back.
    func verify(_ step: ReplyStep, _ payload: ReplyPayload, trace: TraceID) async -> VerificationOutcome<Void> {
        .indeterminate(.localFault)
    }

    /// Never observed.
    func isObserved(_ step: ReplyStep, _ payload: ReplyPayload, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ObservationState {
        .notYet
    }

    /// Resent as committed (never reached).
    func resumption(of step: ReplyStep) -> Resumption<ReplyStep> {
        .resendCommittedBytes
    }
}

/// The steps of `ReplyKind`.
enum ReplyStep: String, IntentStep {
    /// Applies the scripted outcome.
    case decide
}

/// The payload of `ReplyKind`: the room and the scripted outcome of its next run.
struct ReplyPayload: IntentPayload {
    /// The room.
    let room: RoomId
    /// What the next run does.
    let outcome: ReplyOutcome

    /// A payload from its parts.
    init(room: RoomId, outcome: ReplyOutcome) {
        self.room = room
        self.outcome = outcome
    }

    /// Decodes `{room, outcome}`.
    init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        outcome = try ReplyOutcome(json: try json.member("outcome"))
    }

    /// Encodes `{room, outcome}`.
    func jsonValue() -> JSONValue {
        ["room": room.jsonValue(), "outcome": outcome.jsonValue()]
    }
}

/// What a scripted reply does when it runs.
enum ReplyOutcome: Sendable, Equatable {
    /// Parks with the reason.
    case park(ParkReason)
    /// The server refuses it (`M_FORBIDDEN`).
    case refuse
    /// It goes out.
    case send

    /// Decodes `["park", reason]`, `["refuse"]` or `["send"]`.
    init(json: JSONView) throws(JSONDecodingError) {
        let parts = try json.elements()
        switch (try parts.first?.string(), parts.count) {
        case ("park", 2): self = .park(try ParkReason(json: parts[1]))
        case ("refuse", 1): self = .refuse
        case ("send", 1): self = .send
        default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "test.reply.outcome")))
        }
    }

    /// Encodes the array form.
    func jsonValue() -> JSONValue {
        switch self {
        case .park(let reason): ["park", reason.jsonValue()]
        case .refuse: ["refuse"]
        case .send: ["send"]
        }
    }
}
