internal import FabricAPI
package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// `sync.roomAdmin` (DC 12.1): one room-administration request on no lane, answered by its response.
///
/// Aliases, directory visibility, reports, room upgrades and third-party invitations share one kind because
/// they share one shape: a single request built from the committed payload, whose effect is either a value the
/// server holds (an alias, a visibility, a tombstone) or has none the client can read back (a report, an
/// invitation). `RoomAdminRequests` issues the request and reads the effect back; this type is the intent
/// contract around it.
///
/// A request's outcome may be unknown (a lost response), so the step is `requiresVerification`: the engine
/// reads the effect back before it sends, an intent's first request included, and sends only when the effect is
/// absent, so an alias that already points at the room or a room that already carries its tombstone is done without a
/// request. A room upgrade is the case that needs it (a second `POST /upgrade` would replace the replacement); for the
/// actions with nothing to read back the read-back answers "absent", so a lost report is sent again, which can only
/// deliver the same complaint twice.
///
/// An upgrade then settles: the kind queues `sync.migrateRoomSettings` for the new room and, for an upgrade this
/// intent made, waits until sync has placed the user's join of it (the server joins the upgrader), so the handle
/// resolves when the new room is in the room list. A tombstone the read-back finds that another user sent is not
/// this intent's upgrade: the server joins nobody else to that replacement, so the intent resolves with the
/// replacement at once (joining it is the user's own action, and the queued migration bounds its own wait for it).
///
/// ```swift
/// try kinds.register(MigrateRoomSettingsKind(context: context, documents: SharedDocumentImport(kinds: kinds)))
/// try kinds.register(RoomAdminKind(context: context, creator: IntentCreator(kinds: kinds)))
/// ```
package struct RoomAdminKind: IntentKind {
    /// `sync.roomAdmin`.
    package static let id = IntentKindID("sync.roomAdmin")
    /// The user sees it.
    package static let profile = RetryProfile.userVisible
    /// The request.
    package static let initialStep = RoomAdminStep.request
    /// Only the hour without a connection waits for the user: an act made offline that waited an hour is held, never
    /// done by itself (audit row 14, DESIGN 3.12.3).
    package static let userParking = UserParking.mayPark
    /// Held after an hour without a connection, as the person's messages are.
    package static func connectivityBound(on lane: LaneKind) -> ConnectivityBound? {
        ConnectivityBounds.personsAct
    }
    /// No ordering with the room's sends.
    package static let permittedLanes: Set<LaneKind> = [.independent]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly
    /// Kept so the producer can read the replacement room of an upgrade after its handle resolved.
    package static let succeededRetention = SucceededRetention.keepForDisplay

    /// The requests.
    private let requests: RoomAdminRequests
    /// Creates the settings migration of an upgrade.
    private let creator: IntentCreator

    /// A kind sending through `context`; `creator` must know `MigrateRoomSettingsKind`.
    package init(context: RoomAdminContext, creator: IntentCreator) {
        requests = RoomAdminRequests(device: context.device, sender: context.sender, identity: context.identity)
        self.creator = creator
    }

    /// The request is sent once and read back after an unknown outcome; `settle` is local.
    package func placement(of step: RoomAdminStep) -> StepPlacement {
        switch step {
        case .request: .remote(.requiresVerification, .response)
        case .settle: .local(.ordinary)
        }
    }

    /// Independent of every lane.
    package func lane(for payload: RoomAdminPayload) -> Lane {
        .independent
    }

    /// `settle`: queues the settings migration of the upgraded room, then waits for the user's join of it when this
    /// intent made the upgrade and is done when another user did.
    package func runLocal(_ step: RoomAdminStep, _ payload: RoomAdminPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<RoomAdminStep, RoomAdminPayload>
    {
        guard case .settle = step, let replacement = payload.stage.replacement, let predecessor = payload.command.action.upgradedRoom else {
            return .failed(.localFault)
        }
        let migration = MigrateRoomSettingsPayload(predecessor: predecessor, successor: replacement, stage: .fresh)
        _ = try creator.insert(
            NewIntent<MigrateRoomSettingsKind>(
                id: IntentID.random(), payload: migration, key: MigrateRoomSettingsKind.key(for: migration), source: .internalWork, dependencies: [],
                trace: TraceID.random()),
            in: &txn)
        switch payload.stage {
        case .upgraded: return .awaitObservation(.settle, payload)
        case .replacedByOther: return .succeeded
        case .requested: return .failed(.localFault)
        }
    }

    /// The request.
    package func runRemote(_ step: RoomAdminStep, _ payload: RoomAdminPayload, trace: TraceID) async throws(RemoteFailure) -> RoomAdminAnswer {
        try await requests.send(payload.command.action, trace: trace)
    }

    /// An upgrade goes on to `settle`; every other request is done.
    package func record(_ step: RoomAdminStep, _ response: RoomAdminAnswer, _ payload: RoomAdminPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<RoomAdminStep, RoomAdminPayload>
    {
        switch response {
        case .done: .succeeded
        case .upgraded(let replacement): .next(.settle, RoomAdminPayload(command: payload.command, stage: .upgraded(replacement)))
        case .replacedByOther(let replacement): .next(.settle, RoomAdminPayload(command: payload.command, stage: .replacedByOther(replacement)))
        }
    }

    /// A definitive rejection is a failure the user sees; the cases whose rejection can mean "already so" were
    /// read back in `runRemote`.
    package func interpret(_ rejection: ErrorCode, at step: RoomAdminStep) -> RejectionMeaning {
        .failure
    }

    /// Reads the effect back (see `RoomAdminRequests.readBack`).
    package func verify(_ step: RoomAdminStep, _ payload: RoomAdminPayload, trace: TraceID) async -> VerificationOutcome<RoomAdminAnswer> {
        await requests.readBack(payload.command.action, trace: trace)
    }

    /// Observed once the store shows the user joined to the replacement room, or past it (left or banned), where
    /// no join is coming and waiting would never end.
    package func isObserved(_ step: RoomAdminStep, _ payload: RoomAdminPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        guard case .upgraded(let replacement) = payload.stage, case .interned(let nid) = try snapshot.lookup(replacement),
            case .known(let meta) = try RoomMetaStore.presence(of: nid, in: snapshot)
        else {
            return .notYet
        }
        switch meta.ownMembership {
        case .joined, .left, .banned: return .observed
        case .invited, .knocked, .outsider: return .notYet
        }
    }

    /// The same request again, after the read-back found no effect.
    package func resumption(of step: RoomAdminStep) -> Resumption<RoomAdminStep> {
        .resendCommittedBytes
    }

    /// Membership changes of the replacement room re-check the observation.
    package func watchedChanges(for step: RoomAdminStep, _ payload: RoomAdminPayload) -> ObservationWatch {
        guard let replacement = payload.stage.replacement else {
            return .everyCommit
        }
        return .changes([WatchedChange(kind: .membership, scope: .room(replacement))])
    }
}

/// The steps of `sync.roomAdmin`.
package enum RoomAdminStep: String, IntentStep {
    /// The request.
    case request
    /// An upgrade's migration and the wait for the new room.
    case settle
}

/// What a request of `sync.roomAdmin` answered.
package enum RoomAdminAnswer: Sendable, Equatable {
    /// The request took effect and has nothing to report.
    case done
    /// The request replaced the room by this one.
    case upgraded(RoomId)
    /// The room already carried the tombstone of another user, naming this replacement; no request was needed.
    case replacedByOther(RoomId)
}

/// Whether an upgrade has been answered yet.
package enum RoomAdminStage: Sendable, Hashable {
    /// Not answered, or not an upgrade.
    case requested
    /// This intent's upgrade was answered with this replacement room, which the server joins the user to.
    case upgraded(RoomId)
    /// Another user's tombstone names this replacement room; the server does not join this user to it.
    case replacedByOther(RoomId)
}

extension RoomAdminStage {
    /// The replacement room, whoever upgraded.
    var replacement: RoomId? {
        switch self {
        case .requested: nil
        case .upgraded(let room), .replacedByOther(let room): room
        }
    }
}

/// Who sent the tombstone a payload keeps, as its JSON form spells it.
private enum StoredUpgrader: String, JSONCodable {
    /// Another user's tombstone.
    case other

    /// Decodes `"other"`.
    init(json: JSONView) throws(JSONDecodingError) {
        guard let upgrader = StoredUpgrader(rawValue: try json.string()) else {
            throw SendText.violation("sync.roomAdmin.upgrader")
        }
        self = upgrader
    }

    /// The JSON string.
    func jsonValue() -> JSONValue {
        .string(rawValue)
    }
}

/// The persisted state of one `sync.roomAdmin`: the command and, for an upgrade, the replacement once known.
///
/// JSON form `{"command", "replacement": null | room id, "upgrader": "other"}`; `upgrader` is present only for a
/// replacement named by another user's tombstone.
package struct RoomAdminPayload: IntentPayload {
    /// What to do.
    package let command: RoomAdminCommand
    /// Whether an upgrade was answered.
    package let stage: RoomAdminStage

    /// A payload from its parts.
    package init(command: RoomAdminCommand, stage: RoomAdminStage) {
        self.command = command
        self.stage = stage
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        command = try json.decode(RoomAdminCommand.self, at: "command")
        let replacement = try SendText.nullable(RoomId.self, at: "replacement", of: json)
        let upgrader = try SendText.nullable(StoredUpgrader.self, at: "upgrader", of: json)
        switch (replacement, upgrader) {
        case (nil, nil): stage = .requested
        case (let room?, nil): stage = .upgraded(room)
        case (let room?, .other?): stage = .replacedByOther(room)
        case (nil, .other?): throw SendText.violation("sync.roomAdmin.upgrader")
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        let replacement: JSONValue = stage.replacement?.jsonValue() ?? .null
        switch stage {
        case .requested, .upgraded: return ["command": command.jsonValue(), "replacement": replacement]
        case .replacedByOther:
            return ["command": command.jsonValue(), "replacement": replacement, "upgrader": StoredUpgrader.other.jsonValue()]
        }
    }
}

/// Imports `RoomAdminCommand`: one independent intent.
struct RoomAdminHandler: CommandHandler {
    /// The payload.
    typealias Payload = RoomAdminCommand
    /// Creates the intent; its registry holds `RoomAdminKind`.
    let creator: IntentCreator

    /// Creates the intent; a report's is tracked from its creation, so the report form's Don't Send can take it back
    /// while none of its request has left this Mac.
    func handle(_ command: ImportedCommand<RoomAdminCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        let payload = RoomAdminPayload(command: command.payload, stage: .requested)
        let transmission: CreationTransmission =
            switch command.payload.action {
            case .reportEvent, .reportRoom, .reportUser: .trackedFromCreation
            default: .untracked
            }
        _ = try creator.insert(NewIntent<RoomAdminKind>(command: command.context, payload: payload), transmission: transmission, in: &txn)
    }
}
