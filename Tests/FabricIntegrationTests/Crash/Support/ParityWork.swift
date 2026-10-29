import FabricCore
import FabricJSON
import FabricStore
import FabricWork

/// The send command the inbox case submits: imported into one `ParitySendKind` intent with the command's ID.
struct ParitySendCommand: CommandPayload {
    /// `parity.send`.
    static let kind = CommandKindID("parity.send")
    /// One version.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The room.
    let room: RoomId
    /// The text.
    let body: String
    /// The transaction ID, fixed at submission.
    let txnId: TransactionId

    /// A send.
    init(room: RoomId, body: String, txnId: TransactionId) {
        self.room = room
        self.body = body
        self.txnId = txnId
    }

    /// Decodes `{room, body, txnId}`.
    init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        body = try json.decode(String.self, at: "body")
        txnId = try json.decode(TransactionId.self, at: "txnId")
    }

    /// Encodes `{room, body, txnId}`.
    func jsonValue() -> JSONValue {
        ["room": room.jsonValue(), "body": .string(body), "txnId": txnId.jsonValue()]
    }
}

/// Imports a send command as one send intent.
struct ParitySendHandler: CommandHandler {
    /// Creates the intents.
    let creator: IntentCreator

    /// One send intent per command, carrying its transaction ID.
    func handle(_ command: ImportedCommand<ParitySendCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        let payload = ParitySendPayload(room: command.payload.room, body: command.payload.body, txnId: command.payload.txnId)
        _ = try creator.insert(NewIntent<ParitySendKind>(command: command.context, payload: payload), in: &txn)
    }
}

/// A room send reduced to one remote step: `PUT` the body with the transaction ID, resent with the same ID after a
/// failure. Enough for the inbox case's successor to show each surviving command delivered once, in order.
struct ParitySendKind: IntentKind {
    /// `parity.send`.
    static let id = IntentKindID("parity.send")
    /// Room sends are user-visible.
    static let profile = RetryProfile.userVisible
    /// The only step.
    static let initialStep = ParitySendStep.transmit
    /// It never parks on the user.
    static let userParking = UserParking.never
    /// Room lanes only.
    static let permittedLanes: Set<LaneKind> = [.room]
    /// One payload version.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The server.
    let server: ParityServer

    /// One idempotent remote step.
    func placement(of step: ParitySendStep) -> StepPlacement {
        .remote(.idempotent, .response)
    }

    /// The room's lane.
    func lane(for payload: ParitySendPayload) -> Lane {
        .serial(.room(payload.room))
    }

    /// There is no local step.
    func runLocal(_ step: ParitySendStep, _ payload: ParitySendPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<ParitySendStep, ParitySendPayload>
    {
        .failed(.localFault)
    }

    /// `PUT` the body under the transaction ID.
    func runRemote(_ step: ParitySendStep, _ payload: ParitySendPayload, trace: TraceID) async throws(RemoteFailure)
        -> String
    {
        await server.send(txnId: payload.txnId, body: payload.body)
    }

    /// The event ID proves the effect.
    func record(
        _ step: ParitySendStep, _ response: String, _ payload: ParitySendPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<ParitySendStep, ParitySendPayload> {
        .succeeded
    }

    /// Every rejection is a failure.
    func interpret(_ rejection: ErrorCode, at step: ParitySendStep) -> RejectionMeaning {
        .failure
    }

    /// Sends are verified by their response only.
    func verify(_ step: ParitySendStep, _ payload: ParitySendPayload, trace: TraceID) async -> VerificationOutcome<String> {
        .indeterminate(.localFault)
    }

    /// Sends are not observed.
    func isObserved(_ step: ParitySendStep, _ payload: ParitySendPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// The same transaction ID again.
    func resumption(of step: ParitySendStep) -> Resumption<ParitySendStep> {
        .resendCommittedBytes
    }
}

/// The step of `ParitySendKind`.
enum ParitySendStep: String, IntentStep {
    /// Send the body.
    case transmit
}

/// The payload of `ParitySendKind`.
struct ParitySendPayload: IntentPayload {
    /// The room.
    let room: RoomId
    /// The text.
    let body: String
    /// The transaction ID.
    let txnId: TransactionId

    /// A payload from its parts.
    init(room: RoomId, body: String, txnId: TransactionId) {
        self.room = room
        self.body = body
        self.txnId = txnId
    }

    /// Decodes `{room, body, txnId}`.
    init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        body = try json.decode(String.self, at: "body")
        txnId = try json.decode(TransactionId.self, at: "txnId")
    }

    /// Encodes `{room, body, txnId}`.
    func jsonValue() -> JSONValue {
        ["room": room.jsonValue(), "body": .string(body), "txnId": txnId.jsonValue()]
    }
}

/// The server double of the inbox successor: records each `PUT` once per transaction ID, as a homeserver applies a
/// repeated transaction ID once.
actor ParityServer {
    /// The sends applied, in arrival order.
    private(set) var delivered: [ParityDelivery] = []
    /// Every `PUT`, repeats included.
    private(set) var requests = 0

    /// Applies one send and returns its event ID.
    func send(txnId: TransactionId, body: String) -> String {
        requests += 1
        if !delivered.contains(where: { $0.txnId == txnId }) {
            delivered.append(ParityDelivery(txnId: txnId, body: body))
        }
        return "$event-\(txnId.rawValue)"
    }
}

/// One send the server applied.
struct ParityDelivery: Sendable, Hashable {
    /// Its transaction ID.
    let txnId: TransactionId
    /// Its body.
    let body: String
}

/// Work conditions that never change: online, credential epoch 1.
struct ParityConditions: WorkConditions {
    /// Online.
    func current() -> WorkConditionSnapshot {
        WorkConditionSnapshot(path: .satisfied, credentials: CredentialEpoch(1))
    }

    /// No changes.
    func events() -> TrackedStream<WorkConditionEvent> {
        .ended()
    }
}
