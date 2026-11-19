internal import FabricCore
internal import FabricJSON
internal import FabricStore

/// An intent kind with its associated types erased, so the engine can hold kinds of different payloads in one
/// registry and drive them from stored rows: steps by raw value, payloads as decoded values it hands back.
///
/// `KindBox` is the only conformance; it decodes and casts back to the kind's own types, so a mismatch is a
/// Fabric bug reported as `constraint(storeInvariant)`, never a crash.
protocol ErasedIntentKind: Sendable {
    /// The kind's identifier.
    var id: IntentKindID { get }
    /// The retry profile.
    var profile: RetryProfile { get }
    /// Whether a step may park on the user.
    var userParking: UserParking { get }
    /// The lane kinds the kind may use.
    var permittedLanes: Set<LaneKind> { get }
    /// What happens to a succeeded row.
    var succeededRetention: SucceededRetention { get }
    /// How long an intent on a lane of `lane` may wait for a connection before it is held.
    func connectivityBound(on lane: LaneKind) -> ConnectivityBound?
    /// The bound of an intent stored on `lane`: by its key on a serial lane (a key this build cannot read has none).
    func connectivityBound(of lane: StoredLane) -> ConnectivityBound?
    /// The raw value of the first step.
    var initialStep: String { get }
    /// The placement of a stored step; `nil` when this build does not know the raw value.
    func placement(ofStep step: String) -> StepPlacement?
    /// Where a remote step resumes; `nil` for an unknown raw value.
    func resumption(ofStep step: String) -> ErasedResumption?
    /// Whether a step's payload is still editable; `nil` for an unknown raw value.
    func editability(atStep step: String) -> Editability?
    /// Decodes the kind's payload at a stored version.
    func decodePayload(_ json: JSONView, version: PayloadVersion) throws(JSONDecodingError) -> ErasedPayload
    /// The payload's lane.
    func lane(of payload: ErasedPayload) throws(StoreFailure) -> Lane
    /// Runs a local step.
    func runLocal(_ step: String, _ payload: ErasedPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepTransition
    /// Performs a remote step's request.
    func runRemote(_ step: String, _ payload: ErasedPayload, trace: TraceID) async -> RemoteOutcome
    /// Records a remote response.
    func record(_ step: String, _ response: ErasedResponse, _ payload: ErasedPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepTransition
    /// Interprets a definitive rejection.
    func interpret(_ code: ErrorCode, atStep step: String) -> RejectionMeaning
    /// Reads back whether a step's effect exists.
    func verify(_ step: String, _ payload: ErasedPayload, trace: TraceID) async -> VerificationOutcome<ErasedResponse>
    /// Whether the store shows an awaited effect.
    func isObserved(_ step: String, _ payload: ErasedPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    /// Waits for the step's readiness conditions.
    func awaitReadiness(for step: String, _ payload: ErasedPayload) async
    /// The store changes that re-check an observation.
    func watchedChanges(for step: String, _ payload: ErasedPayload) -> ObservationWatch
    /// The order the kind's due intents start in.
    func startOrder(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> IntentStartOrder
    /// Whether a stale intent is dropped.
    func staleDisposal(_ payload: ErasedPayload, in txn: inout WriteTransaction) throws(StoreFailure) -> StaleDisposal
    /// Who answers a definitive failure.
    func failing(_ payload: ErasedPayload, because reason: TerminalReason, in txn: inout WriteTransaction) throws(StoreFailure)
        -> FailureHandling
    /// Releases what the intent kept outside the store, after `record` of `step` ended it and committed.
    func recordedEnd(of step: String, _ payload: ErasedPayload)
}

/// A decoded payload of some kind.
struct ErasedPayload: Sendable {
    /// The kind's payload value.
    let value: any IntentPayload
}

/// A remote step's response of some kind.
struct ErasedResponse: Sendable {
    /// The kind's response value.
    let value: any Sendable
}

/// A remote step's result.
enum RemoteOutcome: Sendable {
    /// The request succeeded.
    case response(ErasedResponse)
    /// The request failed.
    case failure(RemoteFailure)
}

/// `Resumption` with the step as its raw value.
enum ErasedResumption: Sendable, Hashable {
    /// Resend the committed bytes.
    case resendCommittedBytes
    /// Return to this step.
    case rebaseFrom(String)
}

/// `StepResult` with the step as its raw value and the payload encoded at the kind's current version.
enum StepTransition: Sendable {
    /// Continue at `step` with `payload`.
    case next(step: String, payload: WrittenPayload)
    /// Continue at `step` with `payload` once `pause` has passed.
    case nextAfter(step: String, payload: WrittenPayload, pause: Duration)
    /// Wait at `step` for the store to show the effect, re-checked after the watched changes.
    case awaitObservation(step: String, payload: WrittenPayload, watch: ObservationWatch)
    /// Done.
    case succeeded
    /// Hold for the user or for repair.
    case park(ParkReason)
    /// Failed for good.
    case failed(TerminalReason)
}

/// A step's payload as the row stores it: its JSON and the version it asks to be written at.
struct WrittenPayload: Sendable {
    /// The payload's JSON.
    let json: JSONValue
    /// The version the payload names (`IntentPayload.writtenPayloadVersion`); nil writes the kind's current.
    let version: Int64?

    /// The stored form of `payload`.
    init(_ payload: some IntentPayload) {
        json = payload.jsonValue()
        version = payload.writtenPayloadVersion
    }
}

/// The type-erasing box of one kind.
struct KindBox<Kind: IntentKind>: ErasedIntentKind {
    /// The kind.
    let kind: Kind

    /// `Kind.id`.
    var id: IntentKindID { Kind.id }
    /// `Kind.profile`.
    var profile: RetryProfile { Kind.profile }
    /// `Kind.userParking`.
    var userParking: UserParking { Kind.userParking }
    /// `Kind.permittedLanes`.
    var permittedLanes: Set<LaneKind> { Kind.permittedLanes }
    /// `Kind.succeededRetention`.
    var succeededRetention: SucceededRetention { Kind.succeededRetention }
    /// `Kind.connectivityBound(on:)`.
    func connectivityBound(on lane: LaneKind) -> ConnectivityBound? { Kind.connectivityBound(on: lane) }
    /// `Kind.connectivityBound(onKey:)` of the stored lane's key.
    func connectivityBound(of lane: StoredLane) -> ConnectivityBound? {
        switch lane {
        case .independent:
            return Kind.connectivityBound(on: .independent)
        case .serial(let text, _):
            guard let key = try? LaneKey(encoded: text) else {
                return nil
            }
            return Kind.connectivityBound(onKey: key)
        }
    }
    /// `Kind.initialStep`'s raw value.
    var initialStep: String { Kind.initialStep.rawValue }

    /// The kind's placement of a known step.
    func placement(ofStep step: String) -> StepPlacement? {
        Kind.Step(rawValue: step).map(kind.placement(of:))
    }

    /// The kind's resumption of a known step.
    func resumption(ofStep step: String) -> ErasedResumption? {
        Kind.Step(rawValue: step).map { known in
            switch kind.resumption(of: known) {
            case .resendCommittedBytes: .resendCommittedBytes
            case .rebaseFrom(let target): .rebaseFrom(target.rawValue)
            }
        }
    }

    /// The kind's editability at a known step.
    func editability(atStep step: String) -> Editability? {
        Kind.Step(rawValue: step).map(kind.editability(at:))
    }

    /// `Kind.decodePayload`.
    func decodePayload(_ json: JSONView, version: PayloadVersion) throws(JSONDecodingError) -> ErasedPayload {
        ErasedPayload(value: try Kind.decodePayload(json, version: version))
    }

    /// The kind's lane for the payload.
    func lane(of payload: ErasedPayload) throws(StoreFailure) -> Lane {
        kind.lane(for: try typed(payload))
    }

    /// The kind's local step.
    func runLocal(_ step: String, _ payload: ErasedPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepTransition
    {
        let result = try kind.runLocal(try typedStep(step), try typed(payload), in: &txn)
        return transition(result)
    }

    /// The kind's remote step.
    func runRemote(_ step: String, _ payload: ErasedPayload, trace: TraceID) async -> RemoteOutcome {
        let known: Kind.Step
        let typedPayload: Kind.Payload
        do {
            known = try typedStep(step)
            typedPayload = try typed(payload)
        } catch {
            return .failure(.classified(.localFault))
        }
        do {
            return .response(ErasedResponse(value: try await kind.runRemote(known, typedPayload, trace: trace)))
        } catch {
            return .failure(error)
        }
    }

    /// The kind's recording of a response.
    func record(_ step: String, _ response: ErasedResponse, _ payload: ErasedPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepTransition
    {
        guard let typedResponse = response.value as? Kind.Response else {
            throw Self.mismatch("response")
        }
        return transition(try kind.record(try typedStep(step), typedResponse, try typed(payload), in: &txn))
    }

    /// The kind's interpretation; an unknown step is a failure.
    func interpret(_ code: ErrorCode, atStep step: String) -> RejectionMeaning {
        Kind.Step(rawValue: step).map { kind.interpret(code, at: $0) } ?? .failure
    }

    /// The kind's read-back.
    func verify(_ step: String, _ payload: ErasedPayload, trace: TraceID) async -> VerificationOutcome<ErasedResponse> {
        let known: Kind.Step
        let typedPayload: Kind.Payload
        do {
            known = try typedStep(step)
            typedPayload = try typed(payload)
        } catch {
            return .indeterminate(.localFault)
        }
        switch await kind.verify(known, typedPayload, trace: trace) {
        case .present(let response): return .present(ErasedResponse(value: response))
        case .absent: return .absent
        case .indeterminate(let failure): return .indeterminate(failure)
        }
    }

    /// The kind's observation check.
    func isObserved(_ step: String, _ payload: ErasedPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        try kind.isObserved(try typedStep(step), try typed(payload), in: snapshot)
    }

    /// The kind's readiness wait; nothing to wait for when the values do not decode.
    func awaitReadiness(for step: String, _ payload: ErasedPayload) async {
        guard let known = Kind.Step(rawValue: step), let typedPayload = payload.value as? Kind.Payload else {
            return
        }
        await kind.awaitReadiness(for: known, typedPayload)
    }

    /// The kind's watch; every commit when the values do not decode.
    func watchedChanges(for step: String, _ payload: ErasedPayload) -> ObservationWatch {
        guard let known = Kind.Step(rawValue: step), let typedPayload = payload.value as? Kind.Payload else {
            return .everyCommit
        }
        return kind.watchedChanges(for: known, typedPayload)
    }

    /// The kind's start order.
    func startOrder(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> IntentStartOrder {
        try kind.startOrder(in: snapshot)
    }

    /// The kind's answer to a stale intent.
    func staleDisposal(_ payload: ErasedPayload, in txn: inout WriteTransaction) throws(StoreFailure) -> StaleDisposal {
        try kind.staleDisposal(try typed(payload), in: &txn)
    }

    /// The kind's answer to a definitive failure.
    func failing(_ payload: ErasedPayload, because reason: TerminalReason, in txn: inout WriteTransaction) throws(StoreFailure)
        -> FailureHandling
    {
        try kind.failing(try typed(payload), because: reason, in: &txn)
    }

    /// The kind's release after an ending record committed; an unknown step or another kind's payload releases nothing.
    func recordedEnd(of step: String, _ payload: ErasedPayload) {
        guard let typedStep = Kind.Step(rawValue: step), let typedPayload = payload.value as? Kind.Payload else {
            return
        }
        kind.recordedEnd(of: typedStep, typedPayload)
    }

    /// The step result with raw steps and the payload encoded at the current version.
    private func transition(_ result: StepResult<Kind.Step, Kind.Payload>) -> StepTransition {
        switch result {
        case .next(let step, let payload):
            .next(step: step.rawValue, payload: WrittenPayload(payload))
        case .nextAfter(let step, let payload, let pause):
            .nextAfter(step: step.rawValue, payload: WrittenPayload(payload), pause: pause)
        case .awaitObservation(let step, let payload):
            .awaitObservation(
                step: step.rawValue, payload: WrittenPayload(payload), watch: kind.watchedChanges(for: step, payload))
        case .succeeded:
            .succeeded
        case .park(let reason):
            .park(reason)
        case .failed(let reason):
            .failed(reason)
        }
    }

    /// The payload as the kind's type.
    private func typed(_ payload: ErasedPayload) throws(StoreFailure) -> Kind.Payload {
        guard let typed = payload.value as? Kind.Payload else {
            throw Self.mismatch("payload")
        }
        return typed
    }

    /// The step as the kind's type.
    private func typedStep(_ step: String) throws(StoreFailure) -> Kind.Step {
        guard let known = Kind.Step(rawValue: step) else {
            throw Self.mismatch("step \(step)")
        }
        return known
    }

    /// The invariant failure of a value handed to the wrong kind.
    private static func mismatch(_ what: String) -> StoreFailure {
        .constraint(ConstraintName(kind: .storeInvariant, detail: "\(Kind.id) was given a \(what) it does not own"))
    }
}
