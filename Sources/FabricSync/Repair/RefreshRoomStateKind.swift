package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// `sync.refreshRoomState` (DC 9.1): fetches a joined room's complete state with `GET /state` when the
/// stream cannot provide it (a join whose state block lacked `m.room.create`, so it counted as a delta), and
/// applies it with the repair procedure's `fetchState` and `applyState` steps, including their `snapshotMissing`
/// refetch and their chunking (DC 6.9).
///
/// Unlike a repair it is not a structural reset: `capture` records the room's `room_epoch` without moving it, so
/// a refresh never makes a running repair's chunks stale, while a repair (or a new membership epoch) makes the
/// refresh restart at `capture`. Its last step deletes the spill file after the snapshot's last chunk
/// committed. Idempotency key `refresh:<room>`, lane `.independent`, any owner.
///
/// It also runs when a stream delta's `state_after` lagged its own timeline for a key that decides who gets the room's
/// keys (DC 6.10). Such a delta committed while this refresh is live finds the key held and adds no refresh, so the
/// refresh answers it: a snapshot fetched before it starts over at its next chunk (`applyChunk` answers `stale`), and a
/// delta that commits after the last chunk sends the refresh back to `capture` from `discardSpill`, since the last chunk
/// wrote `full` and any wait the room shows then is newer than the snapshot.
///
/// ```swift
/// try kinds.register(RefreshRoomStateKind(steps: steps))
/// _ = try RefreshRoomStateKind.enqueue(room, creator: IntentCreator(kinds: kinds), trace: trace, in: &txn)
/// ```
package struct RefreshRoomStateKind: IntentKind {
    /// `sync.refreshRoomState`.
    package static var id: IntentKindID { IntentKindID("sync.refreshRoomState") }
    /// Must eventually succeed: encryption recipients and names depend on complete state.
    package static var profile: RetryProfile { .mustSucceed }
    /// The first step.
    package static var initialStep: RefreshStep { .capture }
    /// Nothing waits for the user.
    package static var userParking: UserParking { .never }
    /// Independent of every lane.
    package static var permittedLanes: Set<LaneKind> { [.independent] }
    /// One payload encoding so far.
    package static var payloadVersions: DeclaredPayloadVersions { .firstOnly }

    /// The snapshot steps.
    private let steps: StateSnapshotSteps

    /// A refresh kind over `steps`.
    package init(steps: StateSnapshotSteps) {
        self.steps = steps
    }

    /// Queues a refresh of `room` unless one is live.
    package static func enqueue(_ room: RoomId, creator: IntentCreator, trace: TraceID, in txn: inout WriteTransaction) throws(StoreFailure)
        -> IntentID
    {
        let id = IntentID.random()
        let new = NewIntent<RefreshRoomStateKind>(
            id: id, payload: RefreshRoomStatePayload(intent: id, room: room, progress: .capturing), key: key(of: room), source: .internalWork,
            dependencies: [], trace: trace)
        switch try creator.insert(new, in: &txn) {
        case .inserted(let intent), .alreadyPresent(let intent), .alreadyLive(let intent): return intent
        }
    }

    /// The live refresh of `room`, `nil` when none is queued or running.
    static func live(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> IntentID? {
        try IntentRecords.liveHolder(of: key(of: room), in: txn)
    }

    /// The idempotency key of `room`'s refresh.
    private static func key(of room: RoomId) -> IdempotencyKey {
        IdempotencyKey(kind: id, naturalText: "refresh:\(room.rawValue)")
    }

    /// The read is remote; everything else is local.
    package func placement(of step: RefreshStep) -> StepPlacement {
        switch step {
        case .fetchState: .remote(.idempotent, .response)
        case .capture, .applyState, .discardSpill: .local(.ordinary)
        }
    }

    /// Independent.
    package func lane(for payload: RefreshRoomStatePayload) -> Lane {
        .independent
    }

    /// `capture`, `applyState` and `discardSpill`.
    package func runLocal(_ step: RefreshStep, _ payload: RefreshRoomStatePayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<RefreshStep, RefreshRoomStatePayload>
    {
        switch (step, payload.progress) {
        case (.capture, _):
            guard let capture = try StateSnapshotSteps.observe(payload.room, in: &txn) else {
                return .succeeded
            }
            return .next(.fetchState, payload.at(.fetching(capture)))
        case (.applyState, .applying(let capture, let application)):
            switch try steps.applyChunk(payload.room, intent: payload.intent, capture: capture, application: application, in: &txn) {
            case .stale: return .next(.capture, payload.at(.capturing))
            case .missing: return .next(.fetchState, payload.at(.fetching(capture)))
            case .applied(let next): return .next(.applyState, payload.at(.applying(capture, next)))
            case .finished: return .next(.discardSpill, payload.at(.finished))
            }
        case (.discardSpill, _):
            steps.discardSpill(of: payload.intent)
            guard try !StateSnapshotSteps.awaitsRefresh(payload.room, in: txn) else {
                return .next(.capture, payload.at(.capturing))
            }
            return .succeeded
        case (.fetchState, _), (.applyState, _):
            return .failed(.localFault)
        }
    }

    /// `fetchState`.
    package func runRemote(_ step: RefreshStep, _ payload: RefreshRoomStatePayload, trace: TraceID) async throws(RemoteFailure)
        -> RepairResponse
    {
        guard case .fetchState = step else {
            throw .classified(.localFault)
        }
        switch try await steps.fetch(payload.room, intent: payload.intent, trace: trace) {
        case .spilled(let application): return .snapshot(application)
        case .rejected(let code): return .rejected(code)
        }
    }

    /// A spilled snapshot goes on to `applyState`; a refused one ends the refresh (the user can no longer read
    /// the room's state; the membership machine follows the stream).
    package func record(
        _ step: RefreshStep, _ response: RepairResponse, _ payload: RefreshRoomStatePayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<RefreshStep, RefreshRoomStatePayload> {
        switch (step, response, payload.progress) {
        case (.fetchState, .snapshot(let application), .fetching(let capture)):
            return .next(.applyState, payload.at(.applying(capture, application)))
        case (.fetchState, .rejected(let code), .fetching):
            return .failed(.rejected(code))
        case (.fetchState, _, _), (.capture, _, _), (.applyState, _, _), (.discardSpill, _, _):
            return .failed(.localFault)
        }
    }

    /// Never asked: `fetchState` returns definitive rejections as responses.
    package func interpret(_ rejection: ErrorCode, at step: RefreshStep) -> RejectionMeaning {
        .failure
    }

    /// Never asked: the read is confirmed by its response.
    package func verify(_ step: RefreshStep, _ payload: RefreshRoomStatePayload, trace: TraceID) async -> VerificationOutcome<RepairResponse> {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: RefreshStep, _ payload: RefreshRoomStatePayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// The read is simply read again.
    package func resumption(of step: RefreshStep) -> Resumption<RefreshStep> {
        .resendCommittedBytes
    }
}

/// The persisted state of one `sync.refreshRoomState` intent.
package struct RefreshRoomStatePayload: IntentPayload {
    /// The intent's own ID, which names its spill file.
    package let intent: IntentID
    /// The room.
    package let room: RoomId
    /// Where the refresh stands.
    package let progress: RefreshProgress

    /// A payload from its parts.
    package init(intent: IntentID, room: RoomId, progress: RefreshProgress) {
        self.intent = intent
        self.room = room
        self.progress = progress
    }

    /// Decodes `{intent, room, progress}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        self.init(
            intent: try IntentIDText.decode(json.member("intent")), room: try json.decode(RoomId.self, at: "room"),
            progress: try json.decode(RefreshProgress.self, at: "progress"))
    }

    /// Encodes `{intent, room, progress}`.
    package func jsonValue() -> JSONValue {
        ["intent": .string(intent.description), "room": room.jsonValue(), "progress": progress.jsonValue()]
    }

    /// The same refresh at another point.
    func at(_ progress: RefreshProgress) -> RefreshRoomStatePayload {
        RefreshRoomStatePayload(intent: intent, room: room, progress: progress)
    }
}

/// Where a refresh stands.
package enum RefreshProgress: Sendable, Hashable, JSONCodable {
    /// `capture` comes next.
    case capturing
    /// `fetchState` comes next.
    case fetching(SnapshotCapture)
    /// `applyState` comes next.
    case applying(SnapshotCapture, SnapshotApplication)
    /// The snapshot is applied; only the spill file remains to delete.
    case finished

    /// Decodes the tagged form.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "refreshProgress")
        switch (tagged.tag, tagged.parts.count) {
        case ("capturing", 0): self = .capturing
        case ("fetching", 1): self = .fetching(try SnapshotCapture(json: tagged.parts[0]))
        case ("applying", 2): self = .applying(try SnapshotCapture(json: tagged.parts[0]), try SnapshotApplication(json: tagged.parts[1]))
        case ("finished", 0): self = .finished
        default: throw tagged.unknown()
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .capturing: ["capturing"]
        case .fetching(let capture): ["fetching", capture.jsonValue()]
        case .applying(let capture, let application): ["applying", capture.jsonValue(), application.jsonValue()]
        case .finished: ["finished"]
        }
    }
}

/// The steps of `sync.refreshRoomState`.
package enum RefreshStep: String, IntentStep {
    /// Records the room's epoch.
    case capture
    /// `GET /rooms/{roomId}/state` into the spill file.
    case fetchState
    /// One chunk of the snapshot, repeated.
    case applyState
    /// Deletes the spill file after the last chunk committed.
    case discardSpill
}
