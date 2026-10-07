package import FabricCore
package import FabricJSON
internal import FabricProtocol
package import FabricStore
package import FabricWork

/// `sync.migrateRoomSettings` (DC 9.8): carries the user's settings of an upgraded room to its successor once
/// the user has joined the successor: the room's tags, its room-specific push rules (the `override` and `room`
/// rules named by the old room ID) and its `m.direct` entries.
///
/// The kind never writes a document itself. `copy` queues one shared-document edit per tag, rule and direct
/// entry through `SharedDocumentImport`, so each travels as "latest copy plus patch" like any other edit of
/// that document (DC 13.2) and shows its pending value at once.
///
/// `awaitSuccessor` waits, without a request and without parking, for the store to show the user joined to the
/// successor. A wait that ends by its bound runs the step again, which looks again; a banned user ends the
/// intent. Submit the command the moment the user starts the join (the upgrade intent and the "join the new
/// room" action both do), because the intent is what waits for it.
///
/// ```swift
/// try kinds.register(MigrateRoomSettingsKind(context: context, documents: SharedDocumentImport(kinds: kinds)))
/// ```
package struct MigrateRoomSettingsKind: IntentKind {
    /// `sync.migrateRoomSettings`.
    package static let id = IntentKindID("sync.migrateRoomSettings")
    /// The user sees it.
    package static let profile = RetryProfile.userVisible
    /// The wait for the join.
    package static let initialStep = MigrateRoomSettingsStep.awaitSuccessor
    /// Nothing waits for the user.
    package static let userParking = UserParking.never
    /// Independent.
    package static let permittedLanes: Set<LaneKind> = [.independent]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The longest one wait for the join lasts before the step looks again.
    static let waitBound = Duration.seconds(30)

    /// Where the join is awaited.
    private let context: RoomAdminContext
    /// Queues the document edits.
    private let documents: SharedDocumentImport

    /// A kind reading and waiting through `context` and queuing its edits through `documents`.
    package init(context: RoomAdminContext, documents: SharedDocumentImport) {
        self.context = context
        self.documents = documents
    }

    /// The key of the migration from `predecessor` to `successor`: one live migration per pair.
    static func key(for payload: MigrateRoomSettingsPayload) -> IdempotencyKey {
        IdempotencyKey(kind: id, naturalText: "\(payload.predecessor.rawValue)>\(payload.successor.rawValue)")
    }

    /// `awaitSuccessor` is a wait that resolves without the user, so the engine runs its readiness wait first;
    /// `copy` is ordinary local work.
    package func placement(of step: MigrateRoomSettingsStep) -> StepPlacement {
        switch step {
        case .awaitSuccessor: .local(.freezesRequest)
        case .copy: .local(.ordinary)
        }
    }

    /// Independent.
    package func lane(for payload: MigrateRoomSettingsPayload) -> Lane {
        .independent
    }

    /// Waits for the join, then copies.
    package func runLocal(_ step: MigrateRoomSettingsStep, _ payload: MigrateRoomSettingsPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<MigrateRoomSettingsStep, MigrateRoomSettingsPayload>
    {
        switch step {
        case .awaitSuccessor:
            switch try SuccessorJoin.state(of: payload.successor, in: txn) {
            case .joined: return .next(.copy, payload)
            case .banned: return .failed(.localFault)
            case .notYet: return .next(.awaitSuccessor, payload.waiting(since: try PendingCommit.read(in: txn)))
            }
        case .copy:
            let edits = try RoomSettingsToCarry.read(from: payload.predecessor, to: payload.successor, in: txn)
            for edit in edits {
                _ = try documents.enqueue(edit, intent: NewEditIntent(id: IntentID.random(), source: .internalWork, trace: TraceID.random()), in: &txn)
            }
            return .succeeded
        }
    }

    /// Nothing remote.
    package func runRemote(_ step: MigrateRoomSettingsStep, _ payload: MigrateRoomSettingsPayload, trace: TraceID) async throws(RemoteFailure)
        -> MigrateRoomSettingsAnswer
    {
        throw .classified(.localFault)
    }

    /// Nothing remote.
    package func record(
        _ step: MigrateRoomSettingsStep, _ response: MigrateRoomSettingsAnswer, _ payload: MigrateRoomSettingsPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<MigrateRoomSettingsStep, MigrateRoomSettingsPayload> {
        .failed(.localFault)
    }

    /// Nothing remote.
    package func interpret(_ rejection: ErrorCode, at step: MigrateRoomSettingsStep) -> RejectionMeaning {
        .failure
    }

    /// Nothing remote.
    package func verify(_ step: MigrateRoomSettingsStep, _ payload: MigrateRoomSettingsPayload, trace: TraceID) async
        -> VerificationOutcome<MigrateRoomSettingsAnswer>
    {
        .indeterminate(.localFault)
    }

    /// Nothing is observed.
    package func isObserved(_ step: MigrateRoomSettingsStep, _ payload: MigrateRoomSettingsPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// Nothing remote.
    package func resumption(of step: MigrateRoomSettingsStep) -> Resumption<MigrateRoomSettingsStep> {
        .resendCommittedBytes
    }

    /// Waits until a commit shows the user joined to the successor, or the bound.
    package func awaitReadiness(for step: MigrateRoomSettingsStep, _ payload: MigrateRoomSettingsPayload) async {
        guard case .awaitSuccessor = step else {
            return
        }
        let subscription = context.feed.subscribeToEveryCommit()
        let readers = context.readers
        let successor = payload.successor
        let joined: @Sendable () async -> Bool = {
            let state = try? await readers.read({ snapshot throws(StoreFailure) in try SuccessorJoin.state(of: successor, in: snapshot) }).value
            return state != .notYet
        }
        guard await !joined() else {
            return
        }
        await SendRace.first(within: Self.waitBound, clock: context.time.continuous) {
            for await _ in subscription.wakeups {
                _ = subscription.drain()
                if await joined() {
                    return
                }
            }
        } or: {
            await SendRace.never()
        }
    }
}

/// The steps of `sync.migrateRoomSettings`.
package enum MigrateRoomSettingsStep: String, IntentStep {
    /// The wait for the user's join of the successor.
    case awaitSuccessor
    /// The shared-document edits.
    case copy
}

/// The migration has no remote step, so it has no response.
package struct MigrateRoomSettingsAnswer: Sendable, Equatable {}

/// Whether the wait for the join has looked yet.
package enum MigrateRoomSettingsStage: Sendable, Hashable {
    /// Nothing looked yet.
    case fresh
    /// The wait looked in this commit and waits for a later one.
    case waiting(since: CommitSeq)
}

/// The persisted state of one migration: the two rooms and the wait's state.
///
/// JSON form `{"predecessor", "successor", "since": null | commit}`.
package struct MigrateRoomSettingsPayload: IntentPayload {
    /// The room that was replaced.
    package let predecessor: RoomId
    /// The room that replaced it.
    package let successor: RoomId
    /// The wait's state.
    package let stage: MigrateRoomSettingsStage

    /// A payload from its parts.
    package init(predecessor: RoomId, successor: RoomId, stage: MigrateRoomSettingsStage) {
        self.predecessor = predecessor
        self.successor = successor
        self.stage = stage
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        predecessor = try json.decode(RoomId.self, at: "predecessor")
        successor = try json.decode(RoomId.self, at: "successor")
        if let since = json["since"], !since.isNull {
            stage = .waiting(since: try SendCommits.decode(json, at: "since"))
        } else {
            stage = .fresh
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        let since: JSONValue =
            switch stage {
            case .fresh: .null
            case .waiting(let commit): SendCommits.json(commit)
            }
        return ["predecessor": predecessor.jsonValue(), "successor": successor.jsonValue(), "since": since]
    }

    /// The same migration, having waited in commit `since`.
    func waiting(since: CommitSeq) -> MigrateRoomSettingsPayload {
        MigrateRoomSettingsPayload(predecessor: predecessor, successor: successor, stage: .waiting(since: since))
    }
}

/// Asks the migration of an upgraded room, as "join the new room" does after it queued the join.
///
/// ```swift
/// let command = try Command(MigrateRoomSettingsCommand(predecessor: old, successor: new), lane: .independent, origin: .ui)
/// ```
package struct MigrateRoomSettingsCommand: CommandPayload {
    /// `sync.migrateRoomSettings`.
    package static let kind = CommandKindID("sync.migrateRoomSettings")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The room that was replaced.
    package let predecessor: RoomId
    /// The room that replaced it.
    package let successor: RoomId

    /// A command for the pair.
    package init(predecessor: RoomId, successor: RoomId) {
        self.predecessor = predecessor
        self.successor = successor
    }

    /// Decodes `{"predecessor", "successor"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        predecessor = try json.decode(RoomId.self, at: "predecessor")
        successor = try json.decode(RoomId.self, at: "successor")
    }

    /// Encodes `{"predecessor", "successor"}`.
    package func jsonValue() -> JSONValue {
        ["predecessor": predecessor.jsonValue(), "successor": successor.jsonValue()]
    }
}

/// Imports `MigrateRoomSettingsCommand`: one independent intent per room pair.
struct MigrateRoomSettingsHandler: CommandHandler {
    /// The payload.
    typealias Payload = MigrateRoomSettingsCommand
    /// Creates the intent; its registry holds `MigrateRoomSettingsKind`.
    let creator: IntentCreator

    /// Creates the intent, unless one for the pair is live.
    func handle(_ command: ImportedCommand<MigrateRoomSettingsCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        let payload = MigrateRoomSettingsPayload(predecessor: command.payload.predecessor, successor: command.payload.successor, stage: .fresh)
        _ = try creator.insert(
            NewIntent<MigrateRoomSettingsKind>(command: command.context, payload: payload, key: MigrateRoomSettingsKind.key(for: payload)), in: &txn)
    }
}
