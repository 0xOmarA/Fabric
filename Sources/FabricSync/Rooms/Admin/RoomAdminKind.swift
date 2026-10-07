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
/// An upgrade then settles: the kind queues `sync.migrateRoomSettings` for the new room and waits until sync
/// has placed the user's join of it, so the handle resolves when the new room is in the room list.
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
    /// Nothing waits for the user.
    package static let userParking = UserParking.never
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
        requests = RoomAdminRequests(device: context.device, sender: context.sender)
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

    /// `settle`: queues the settings migration of the upgraded room, then waits for the user's join of it.
    package func runLocal(_ step: RoomAdminStep, _ payload: RoomAdminPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<RoomAdminStep, RoomAdminPayload>
    {
        guard case .settle = step, case .upgraded(let replacement) = payload.stage, let predecessor = payload.command.action.upgradedRoom else {
            return .failed(.localFault)
        }
        let migration = MigrateRoomSettingsPayload(predecessor: predecessor, successor: replacement, stage: .fresh)
        _ = try creator.insert(
            NewIntent<MigrateRoomSettingsKind>(
                id: IntentID.random(), payload: migration, key: MigrateRoomSettingsKind.key(for: migration), source: .internalWork, dependencies: [],
                trace: TraceID.random()),
            in: &txn)
        return .awaitObservation(.settle, payload)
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

    /// Observed once the store shows the user joined to the replacement room.
    package func isObserved(_ step: RoomAdminStep, _ payload: RoomAdminPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        guard case .upgraded(let replacement) = payload.stage, case .interned(let nid) = try snapshot.lookup(replacement),
            case .known(let meta) = try RoomMetaStore.presence(of: nid, in: snapshot), meta.ownMembership == .joined
        else {
            return .notYet
        }
        return .observed
    }

    /// The same request again, after the read-back found no effect.
    package func resumption(of step: RoomAdminStep) -> Resumption<RoomAdminStep> {
        .resendCommittedBytes
    }

    /// Membership changes of the replacement room re-check the observation.
    package func watchedChanges(for step: RoomAdminStep, _ payload: RoomAdminPayload) -> ObservationWatch {
        guard case .upgraded(let replacement) = payload.stage else {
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
    /// The room was replaced by this one.
    case upgraded(RoomId)
}

/// Whether an upgrade has been answered yet.
package enum RoomAdminStage: Sendable, Hashable {
    /// Not answered, or not an upgrade.
    case requested
    /// The upgrade was answered with this replacement room.
    case upgraded(RoomId)
}

/// The persisted state of one `sync.roomAdmin`: the command and, for an upgrade, the replacement once known.
///
/// JSON form `{"command", "replacement": null | room id}`.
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
        stage = try SendText.nullable(RoomId.self, at: "replacement", of: json).map(RoomAdminStage.upgraded) ?? .requested
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        let replacement: JSONValue =
            switch stage {
            case .requested: .null
            case .upgraded(let room): room.jsonValue()
            }
        return ["command": command.jsonValue(), "replacement": replacement]
    }
}

/// Imports `RoomAdminCommand`: one independent intent.
struct RoomAdminHandler: CommandHandler {
    /// The payload.
    typealias Payload = RoomAdminCommand
    /// Creates the intent; its registry holds `RoomAdminKind`.
    let creator: IntentCreator

    /// Creates the intent.
    func handle(_ command: ImportedCommand<RoomAdminCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        let payload = RoomAdminPayload(command: command.payload, stage: .requested)
        _ = try creator.insert(NewIntent<RoomAdminKind>(command: command.context, payload: payload), in: &txn)
    }
}
