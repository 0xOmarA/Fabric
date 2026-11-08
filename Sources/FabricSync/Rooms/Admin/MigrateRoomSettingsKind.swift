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
/// successor; only a commit that changed membership wakes it. A wait that ends by its bound runs the step
/// again, which looks again, and every look is counted in the payload: after `SuccessorWait.looks` looks the
/// intent ends as `TerminalReason.gaveUp`, so a join that never happens (a refused "join the new room", a user
/// who left the successor, an upgrade another admin made while this user is not in the new room) cannot keep a
/// timer and a snapshot read alive for ever, across restarts. A banned user ends the intent the same way, at
/// once. Submit the command the moment the user starts the join (the upgrade intent and the "join the new
/// room" action both do), because the intent is what waits for it.
///
/// A guest's variant (`SettingsCarry.heldDirectChats`, DC 9.10) composes no shared-document edit, since a guest has no
/// tags or push rules of its own and its direct chats are held: `copy` copies the predecessor's `direct_held` row to the
/// successor with the same inviter, in its transaction, so the successor reads as direct and the upgrade publishes both
/// rooms.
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

    /// Where the join is awaited.
    private let context: RoomAdminContext
    /// Queues the document edits.
    private let documents: SharedDocumentImport
    /// How long and how often the wait looks before it gives up.
    private let wait: SuccessorWait
    /// What `copy` carries over.
    private let carry: SettingsCarry

    /// A full account's kind reading and waiting through `context` and queuing its edits through `documents`, giving up
    /// after `wait`.
    package init(context: RoomAdminContext, documents: SharedDocumentImport, wait: SuccessorWait = .standard) {
        self.init(context: context, documents: documents, wait: wait, carry: .sharedDocuments)
    }

    /// A kind whose `copy` carries what `carry` says.
    package init(context: RoomAdminContext, documents: SharedDocumentImport, wait: SuccessorWait, carry: SettingsCarry) {
        self.context = context
        self.documents = documents
        self.wait = wait
        self.carry = carry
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
            case .banned: return .failed(.gaveUp)
            case .notYet:
                guard let next = payload.looking(within: wait, at: try PendingCommit.read(in: txn)) else {
                    return .failed(.gaveUp)
                }
                return .next(.awaitSuccessor, next)
            }
        case .copy:
            switch carry {
            case .sharedDocuments:
                let edits = try RoomSettingsToCarry.read(from: payload.predecessor, to: payload.successor, in: txn)
                for edit in edits {
                    _ = try documents.enqueue(edit, intent: NewEditIntent(id: IntentID.random(), source: .internalWork, trace: TraceID.random()), in: &txn)
                }
            case .heldDirectChats:
                try copyHeldDirectChat(from: payload.predecessor, to: payload.successor, in: &txn)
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

    /// Waits until a commit that changed membership shows the user joined to the successor, or the bound.
    package func awaitReadiness(for step: MigrateRoomSettingsStep, _ payload: MigrateRoomSettingsPayload) async {
        guard case .awaitSuccessor = step else {
            return
        }
        let subscription = context.feed.subscribe([.membership])
        let readers = context.readers
        let successor = payload.successor
        let joined: @Sendable () async -> Bool = {
            let state = try? await readers.read({ snapshot throws(StoreFailure) in try SuccessorJoin.state(of: successor, in: snapshot) }).value
            return state != .notYet
        }
        guard await !joined() else {
            return
        }
        await SendRace.first(within: wait.bound, time: context.time) {
            for await _ in subscription.wakeups {
                _ = subscription.drain()
                if await joined() {
                    return
                }
            }
        }
    }
}

extension MigrateRoomSettingsKind {
    /// Copies the predecessor's held direct chat, if any, to the successor with the same inviter (DC 9.10).
    private func copyHeldDirectChat(from predecessor: RoomId, to successor: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .interned(let old) = try txn.lookup(predecessor), let inviter = try HeldDirectChats.inviter(of: old, in: txn) else {
            return
        }
        try HeldDirectChats.hold(room: try txn.intern(successor), roomId: successor, inviter: inviter, in: &txn)
    }
}

/// What the settings migration carries to a successor (DC 9.8, 9.10).
package enum SettingsCarry: Sendable, Equatable {
    /// Tags, room push rules and `m.direct` entries through shared-document edits: a full account.
    case sharedDocuments
    /// The predecessor's `direct_held` row only: a guest.
    case heldDirectChats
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

/// How long one wait for the join lasts and how many looks the intent makes before it gives up.
///
/// The bound is counted in looks, never in clock instants, because persisted state never holds a local clock
/// instant (BB 3.7); a look is made once per `bound` of running time, after the wait, so a migration that never sees
/// the join makes its `looks` looks and gives up at the next one, `(looks + 1) * bound` of the app running, and a
/// restart does not restart the count.
///
/// ```swift
/// let kind = MigrateRoomSettingsKind(context: context, documents: documents, wait: SuccessorWait(bound: .seconds(1), looks: 3))
/// ```
package struct SuccessorWait: Sendable, Hashable {
    /// Five minutes a look, 288 looks: a day of running time (and the five minutes before the look that gives up). A
    /// membership change wakes the wait at once, so the bound only paces the looks that find nothing.
    package static let standard = SuccessorWait(bound: .seconds(300), looks: 288)

    /// The longest one wait for the join lasts before the step looks again.
    package let bound: Duration
    /// The looks made before the intent gives up; at least one.
    package let looks: Int

    /// A wait of `looks` looks, `bound` apart; fewer than one look is read as one.
    package init(bound: Duration, looks: Int) {
        self.bound = bound
        self.looks = max(1, looks)
    }
}

/// Whether the wait for the join has looked yet.
package enum MigrateRoomSettingsStage: Sendable, Hashable {
    /// Nothing looked yet.
    case fresh
    /// The wait looked in this commit, finding the join missing, and waits for a later one; after `looksLeft`
    /// more looks that find nothing it gives up.
    case waiting(since: CommitSeq, looksLeft: Int)
}

/// The persisted state of one migration: the two rooms and the wait's state.
///
/// JSON form `{"predecessor", "successor", "since": null | commit, "looksLeft": null | count}`.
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
            stage = .waiting(since: try SendCommits.decode(json, at: "since"), looksLeft: try json.decode(Int.self, at: "looksLeft"))
        } else {
            stage = .fresh
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        let since: JSONValue
        let looksLeft: JSONValue
        switch stage {
        case .fresh:
            since = .null
            looksLeft = .null
        case .waiting(let commit, let left):
            since = SendCommits.json(commit)
            looksLeft = left.jsonValue()
        }
        return ["predecessor": predecessor.jsonValue(), "successor": successor.jsonValue(), "since": since, "looksLeft": looksLeft]
    }

    /// The same migration after one more look that found the join missing, in commit `commit`; `nil` when the
    /// looks `wait` allows are used up.
    package func looking(within wait: SuccessorWait, at commit: CommitSeq) -> MigrateRoomSettingsPayload? {
        let left: Int
        switch stage {
        case .fresh: left = wait.looks - 1
        case .waiting(_, let looksLeft):
            guard looksLeft > 0 else {
                return nil
            }
            left = looksLeft - 1
        }
        return MigrateRoomSettingsPayload(predecessor: predecessor, successor: successor, stage: .waiting(since: commit, looksLeft: left))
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
