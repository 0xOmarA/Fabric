package import FabricAPI
package import FabricCore
internal import FabricJSON
package import FabricStore
package import FabricWork
internal import os

/// The cancellations of key requests whose key came from elsewhere after they went out (EI 1.22), at a bounded pace.
///
/// A key that arrives for a sent request owes the account's other devices a `request_cancellation`, so none of them
/// answers what this Mac already holds. A restore from key backup, an import or a batch of late keys fulfils hundreds of
/// sessions in one transaction; sending each cancellation at once made one `sendToDevice` per session, four at a time,
/// about 190 in eight seconds on the owner's Mac, every one of them also coming back to this Mac in its own `/sync`
/// (a cancellation goes to every own device). So `KeyRequests.fulfil` only marks the row `cancelling` and the pass of
/// `KeyCancellationJob`, which turns owed cancellations into `e2ee.cancelKeyRequest` intents while fewer than
/// `KeyCancellationLimits.inFlight` are live; each waits `KeyCancellationLimits.pace` before it sends. At most `inFlight`
/// cancellations go out per `pace`, whatever fulfilled them; the total stays one per request that went out.
///
/// ```swift
/// try jobs.register(KeyCancellationJob(device: own, creator: creator))
/// try kinds.register(CancelKeyRequestKind(device: own, sender: coordinator, custody: mirror))
/// ```
package enum KeyCancellations {
    /// The single mark item of a pending pass.
    static let pass: [UInt8] = [1]

    /// Marks the pass that sends the owed cancellations.
    static func schedule(in txn: inout WriteTransaction) throws(StoreFailure) {
        try JobMarks.add(job: KeyCancellationJob.name, item: pass, priority: MarkPriority(0), in: &txn)
    }
}

/// How fast owed cancellations go out.
package struct KeyCancellationLimits: Sendable, Equatable {
    /// Cancellation intents live at once.
    package let inFlight: Int
    /// How long each waits before it sends.
    package let pace: Duration

    /// Limits from their parts.
    package init(inFlight: Int, pace: Duration) {
        self.inFlight = inFlight
        self.pace = pace
    }

    /// Five per ten seconds, 30 a minute: a cancellation only spares the other devices an answer this Mac no longer
    /// needs, so it is never worth a burst; a restore of a few hundred sessions is cancelled within minutes.
    package static let standard = KeyCancellationLimits(inFlight: 5, pace: .seconds(10))
}

/// `e2ee.cancelKeyRequests` (EI 1.22): one pass of `KeyCancellations`, an `e2ee.cancelKeyRequest` intent for every owed
/// cancellation, at most `limits.inFlight` live at a time. The drain wakes at every commit, so the next chunk follows as
/// cancellations go out. One line per chunk, never per session.
package struct KeyCancellationJob: DeferredJob {
    /// `e2ee.cancelKeyRequests`.
    package static let name = JobName("e2ee.cancelKeyRequests")
    /// The app or the agent, as key requests are.
    package static let drainPolicy = DrainPolicy.anyOwner
    /// Background maintenance.
    package static let priority = JobPriority.normal
    /// Creates the cancellation intents.
    private let creator: IntentCreator
    /// The pace.
    package let limits: KeyCancellationLimits

    /// A job cancelling through `creator`'s intents at `limits`.
    package init(creator: IntentCreator, limits: KeyCancellationLimits = .standard) {
        self.creator = creator
        self.limits = limits
    }

    /// A chunk while a pass is marked, a cancellation is owed and fewer than `inFlight` are live: how many it may start;
    /// once none is owed or live, an empty chunk whose commit ends the pass. While the last ones are live and none is
    /// owed it asks for nothing: every commit wakes the drain, so a chunk that wrote nothing would wake it again at once
    /// and spin until the last pace ended; the commit that records the last one sent wakes it to end the pass.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<Int> {
        guard !(try JobMarks.next(job: Self.name, limit: 1, in: snapshot)).isEmpty else {
            return .drained
        }
        let live = try snapshot.query(CancellationCount.live, NoBindings()).first ?? 0
        guard (try snapshot.query(CancellationCount.owed, NoBindings()).first ?? 0) > 0 else {
            return live == 0 ? .chunk(0) : .drained
        }
        let room = limits.inFlight - Int(clamping: live)
        return room > 0 ? .chunk(room) : .drained
    }

    /// Nothing off the transaction.
    package func compute(_ plan: Int) async throws(JobFailure) -> Int {
        plan
    }

    /// Starts a cancellation for each of the next `budget` owed ones; ends the pass when none is owed or live.
    package func commit(_ budget: Int, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        let owed = try txn.query(OwedCancellations.next, Int64(budget))
        var started = 0
        for row in owed {
            guard let session = try? MegolmSessionId(row.session), case .interned(let room) = try txn.identifier(of: row.room) else {
                continue
            }
            let insertion = try creator.insert(
                NewIntent<CancelKeyRequestKind>(
                    id: IntentID.random(), payload: RequestKeyPayload(session: session, room: room, requestID: row.requestID, stage: .planned),
                    key: IdempotencyKey(kind: CancelKeyRequestKind.id, naturalText: "\(row.session)|\(row.requestID)"), source: .internalWork,
                    dependencies: [], trace: TraceID.random()),
                in: &txn)
            let intent: IntentID =
                switch insertion {
                case .inserted(let inserted), .alreadyPresent(let inserted), .alreadyLive(let inserted): inserted
                }
            try txn.execute(OwedCancellationClaim.claim, Parameters(row.session, intent.bytes), effect: .bookkeeping)
            started += 1
        }
        guard started > 0 else {
            if (try txn.query(CancellationCount.live, NoBindings()).first ?? 0) == 0 {
                try JobMarks.remove(job: Self.name, item: KeyCancellations.pass, in: &txn)
            }
            return .drained
        }
        Log.crypto.info("key request cancellations started: \(started, privacy: .public) in this chunk")
        return .progressed(processed: started)
    }
}

/// `e2ee.cancelKeyRequest` (EI 1.22): tells the account's other devices that the key of one request arrived from
/// elsewhere. `freeze` (local) commits the plaintext `m.room_key_request` `request_cancellation` for every own device;
/// `send` waits `KeyCancellationLimits.pace` (the pace of `KeyCancellationJob`), then sends it, unless the row was
/// asked again meanwhile, when nothing is sent. Profile `bestEffort`, lane `.independent`.
package struct CancelKeyRequestKind: IntentKind {
    /// `e2ee.cancelKeyRequest`.
    package static let id = IntentKindID("e2ee.cancelKeyRequest")
    /// A cancellation that never goes out costs only an answer the other devices send for nothing.
    package static let profile = RetryProfile.bestEffort
    /// The first step.
    package static let initialStep = CancelKeyRequestStep.freeze
    /// It never waits for the user.
    package static let userParking = UserParking.never
    /// Independent (EI 1.34).
    package static let permittedLanes: Set<LaneKind> = [.independent]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The device whose request is cancelled.
    private let device: OwnDevice
    /// The request coordinator.
    private let sender: any RequestSender
    /// The custody gate (plaintext carries no outbound crypto, so it never waits on it).
    private let custody: any OutboundCustody
    /// How long the send waits.
    private let limits: KeyCancellationLimits

    /// A kind cancelling from `device` through `sender`, each waiting `limits.pace`.
    package init(device: OwnDevice, sender: any RequestSender, custody: any OutboundCustody, limits: KeyCancellationLimits = .standard) {
        self.device = device
        self.sender = sender
        self.custody = custody
        self.limits = limits
    }

    /// `freeze` is local; `send` waits out the pace by observation, then sends.
    package func placement(of step: CancelKeyRequestStep) -> StepPlacement {
        switch step {
        case .freeze: .local(.ordinary)
        case .send: .remote(.idempotent, .observation(deadline: limits.pace))
        }
    }

    /// The wait ends early only when the request row changes, which marks the decryption of its room.
    package func watchedChanges(for step: CancelKeyRequestStep, _ payload: RequestKeyPayload) -> ObservationWatch {
        .changes([WatchedChange(kind: .decryption, scope: .room(payload.room))])
    }

    /// Independent of every other intent.
    package func lane(for payload: RequestKeyPayload) -> Lane {
        .independent
    }

    /// Freezes the cancellation for every own device.
    package func runLocal(_ step: CancelKeyRequestStep, _ payload: RequestKeyPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<CancelKeyRequestStep, RequestKeyPayload>
    {
        guard case .freeze = step else {
            return .failed(.localFault)
        }
        if case .frozen = payload.stage {
            return .awaitObservation(.send, payload)
        }
        guard try isOwed(payload, in: txn) else {
            return .succeeded
        }
        let content: JSONValue = [
            "action": "request_cancellation", "requesting_device_id": device.device.jsonValue(), "request_id": .string(payload.requestID),
        ]
        let frozen = FrozenToDevice(
            eventType: try KeyRequests.eventType(), transaction: TransactionId.generate(),
            body: ["messages": [JSONKey(device.user.rawValue): ["*": content]]], output: .noOutboundOutput)
        return .awaitObservation(.send, payload.at(.frozen(frozen)))
    }

    /// Sends the frozen cancellation.
    package func runRemote(_ step: CancelKeyRequestStep, _ payload: RequestKeyPayload, trace: TraceID) async throws(RemoteFailure)
        -> ToDeviceDelivery
    {
        guard case .send = step, case .frozen(let frozen) = payload.stage else {
            throw .classified(.localFault)
        }
        try await ToDeviceDelivery.send(frozen, from: device, sender: sender, custody: custody, trace: trace)
        return ToDeviceDelivery()
    }

    /// Records the cancellation as sent: the row is fulfilled, unless it was asked again meanwhile.
    package func record(
        _ step: CancelKeyRequestStep, _ response: ToDeviceDelivery, _ payload: RequestKeyPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<CancelKeyRequestStep, RequestKeyPayload> {
        guard case .send = step else {
            return .failed(.localFault)
        }
        if try isOwed(payload, in: txn) {
            try KeyRequestStore.setState(.fulfilled, of: payload.session, in: &txn)
        }
        return .succeeded
    }

    /// A rejected cancellation ends the intent and the row is fulfilled: an answer it would have spared costs nothing.
    package func interpret(_ rejection: ErrorCode, at step: CancelKeyRequestStep) -> RejectionMeaning {
        Log.crypto.notice("key request cancellation rejected: \(rejection.rawValue, privacy: .public)")
        return .failure
    }

    /// The pace ended: the cancellation goes out.
    package func verify(_ step: CancelKeyRequestStep, _ payload: RequestKeyPayload, trace: TraceID) async -> VerificationOutcome<ToDeviceDelivery> {
        .absent
    }

    /// The wait is observed early only when the row no longer owes this cancellation (it was asked again).
    package func isObserved(_ step: CancelKeyRequestStep, _ payload: RequestKeyPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        try isOwed(payload, in: snapshot) ? .notYet : .observed
    }

    /// A cancellation that cannot go out leaves the row fulfilled.
    package func failing(_ payload: RequestKeyPayload, because reason: TerminalReason, in txn: inout WriteTransaction)
        throws(StoreFailure) -> FailureHandling
    {
        if try isOwed(payload, in: txn) {
            try KeyRequestStore.setState(.fulfilled, of: payload.session, in: &txn)
        }
        return .awaitsUser
    }

    /// The frozen bytes are resent as they are.
    package func resumption(of step: CancelKeyRequestStep) -> Resumption<CancelKeyRequestStep> {
        .resendCommittedBytes
    }

    /// Whether the session's row still owes this request's cancellation.
    private func isOwed<Source: CryptoStateSource & ~Copyable>(_ payload: RequestKeyPayload, in source: borrowing Source) throws(StoreFailure) -> Bool {
        guard case .found(let request) = try KeyRequestStore.request(for: payload.session, in: source) else {
            return false
        }
        return request.requestID == payload.requestID && request.state == .cancelling
    }
}

/// The steps of `e2ee.cancelKeyRequest`.
package enum CancelKeyRequestStep: String, IntentStep {
    /// Freezes the cancellation (local).
    case freeze
    /// Waits `KeyCancellationLimits.pace`, then `PUT /sendToDevice/m.room_key_request/{txnId}` (remote, observation).
    case send
}

/// One owed cancellation not yet started.
private struct OwedCancellation: SQLRowDecodable, Sendable {
    /// The session ID.
    let session: String
    /// The request ID.
    let requestID: String
    /// The room.
    let room: RoomNid

    /// Decodes `session_id, request_id, room_nid`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        session = try row.text(0)
        requestID = try row.text(1)
        room = try row.roomNid(2)
    }
}

/// The owed cancellations, oldest request first.
private enum OwedCancellations: StoreQuery {
    /// The next ones, at most the bound.
    case next

    /// The bound.
    typealias Bindings = Int64
    /// One owed cancellation.
    typealias Row = OwedCancellation

    /// The SQL.
    var sql: StaticString {
        "SELECT session_id, request_id, room_nid FROM key_request WHERE state = 5 AND intent_id IS NULL ORDER BY request_id LIMIT ?"
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Owed cancellations, counted.
private enum CancellationCount: StoreQuery {
    /// Started and not yet sent.
    case live
    /// Not yet started.
    case owed

    /// None.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .live: "SELECT count(*) FROM key_request WHERE state = 5 AND intent_id IS NOT NULL"
        case .owed: "SELECT count(*) FROM key_request WHERE state = 5 AND intent_id IS NULL"
        }
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// An owed cancellation handed to its intent.
private enum OwedCancellationClaim: StoreStatement {
    /// Records the intent.
    case claim

    /// The session and the intent.
    typealias Bindings = Parameters<String, [UInt8]>

    /// The SQL.
    var sql: StaticString { "UPDATE key_request SET intent_id = ?2 WHERE session_id = ?1 AND state = 5" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
