package import FabricAPI
package import FabricCore
package import FabricE2EE
internal import FabricJSON
package import FabricStore
package import FabricWork

/// `sync.membership` (DC 12.1, 9.1, 9.2): join, leave, invite, kick, ban, unban, knock and forget on the room's
/// lane, so a send queued after a join waits for it.
///
/// The requests are effect-idempotent (backbone 4.5): repeated after a lost response they change nothing. The
/// user's own join, leave and knock are applied to the store as soon as the server answered (Law 16, DC 9.1),
/// with the epochs and the live-end seal a synced transition has; every change is then confirmed when the store
/// shows it (`observation(30 s)`), else by reading the member event back (C50). Forget needs no observation.
///
/// ```swift
/// try kinds.register(MembershipKind(device: own, sender: coordinator))
/// ```
package struct MembershipKind: IntentKind {
    /// `sync.membership`.
    package static let id = IntentKindID("sync.membership")
    /// The user sees it.
    package static let profile = RetryProfile.userVisible
    /// The only step.
    package static let initialStep = MembershipStep.request
    /// Nothing waits for the user.
    package static let userParking = UserParking.never
    /// The room's lane.
    package static let permittedLanes: Set<LaneKind> = [.room]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The device the request is sent for.
    private let device: OwnDevice
    /// The request coordinator.
    private let sender: any RequestSender

    /// A kind sending for `device` through `sender`.
    package init(device: OwnDevice, sender: any RequestSender) {
        self.device = device
        self.sender = sender
    }

    /// One effect-idempotent request, observed in the store.
    package func placement(of step: MembershipStep) -> StepPlacement {
        .remote(.idempotent, .observation(deadline: .seconds(30)))
    }

    /// The room's lane.
    package func lane(for payload: MembershipCommand) -> Lane {
        .serial(.room(payload.room))
    }

    /// No local step.
    package func runLocal(_ step: MembershipStep, _ payload: MembershipCommand, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<MembershipStep, MembershipCommand>
    {
        .failed(.localFault)
    }

    /// The membership request.
    package func runRemote(_ step: MembershipStep, _ payload: MembershipCommand, trace: TraceID) async throws(RemoteFailure) -> MembershipAnswer {
        let scope = device.scope
        let options = SendOptions(trace: trace)
        let room = payload.room
        let reason = payload.reason.text
        do {
            switch payload.action {
            case .join(let via):
                _ = try await sender.send(JoinRoom(roomIdOrAlias: .room(room), via: via, request: JoinRoomRequest(reason: reason)), scope: scope, options: options)
            case .leave:
                _ = try await sender.send(LeaveRoom(roomId: room, request: LeaveRoomRequest(reason: reason)), scope: scope, options: options)
            case .invite(let user):
                _ = try await sender.send(InviteUser(roomId: room, request: InviteUserRequest(userId: user, reason: reason)), scope: scope, options: options)
            case .kick(let user):
                _ = try await sender.send(Kick(roomId: room, request: KickRequest(userId: user, reason: reason)), scope: scope, options: options)
            case .ban(let user):
                _ = try await sender.send(Ban(roomId: room, request: BanRequest(userId: user, reason: reason)), scope: scope, options: options)
            case .unban(let user):
                _ = try await sender.send(Unban(roomId: room, request: UnbanRequest(userId: user, reason: reason)), scope: scope, options: options)
            case .knock(let via):
                _ = try await sender.send(KnockRoom(roomIdOrAlias: .room(room), via: via, request: KnockRoomRequest(reason: reason)), scope: scope, options: options)
            case .forget:
                _ = try await sender.send(ForgetRoom(roomId: room), scope: scope, options: options)
            }
        } catch {
            throw RemoteFailure(error)
        }
        return MembershipAnswer()
    }

    /// Applies the user's own change at once, then waits for the store to show the change.
    package func record(_ step: MembershipStep, _ response: MembershipAnswer, _ payload: MembershipCommand, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<MembershipStep, MembershipCommand>
    {
        let ingest = RoomStateIngest(account: device.user)
        switch payload.action {
        case .join: _ = try ingest.applyOwnMembership(.joined, room: payload.room, in: &txn)
        case .leave: _ = try ingest.applyOwnMembership(.left, room: payload.room, in: &txn)
        case .knock: _ = try ingest.applyOwnMembership(.knocked, room: payload.room, in: &txn)
        case .forget: return .succeeded
        case .invite, .kick, .ban, .unban: break
        }
        return .awaitObservation(.request, payload)
    }

    /// Already in the requested membership counts as done.
    package func interpret(_ rejection: ErrorCode, at step: MembershipStep) -> RejectionMeaning {
        .failure
    }

    /// Reads the member event back: present when it states the expected membership.
    package func verify(_ step: MembershipStep, _ payload: MembershipCommand, trace: TraceID) async -> VerificationOutcome<MembershipAnswer> {
        guard let expected = MembershipExpectation(payload.action, own: device.user) else {
            return .present(MembershipAnswer())
        }
        guard let type = try? EventType("m.room.member") else {
            return .indeterminate(.localFault)
        }
        let received: Received<JSONValue>
        do {
            received = try await sender.read(
                GetRoomStateWithKey(roomId: payload.room, eventType: type, stateKey: StateKey(expected.user.rawValue), format: nil),
                scope: device.scope, options: ReadOptions(base: SendOptions(trace: trace)))
        } catch .rejected(_, status: 404) {
            return expected.membership == .leave ? .present(MembershipAnswer()) : .absent
        } catch {
            return .indeterminate(error.failureClass ?? .outcomeUnknown)
        }
        guard case .object(let content) = received.value, case .string(let membership) = content["membership"] else {
            return .absent
        }
        return membership == expected.membership.wire ? .present(MembershipAnswer()) : .absent
    }

    /// Observed once the store shows the membership.
    package func isObserved(_ step: MembershipStep, _ payload: MembershipCommand, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        guard let expected = MembershipExpectation(payload.action, own: device.user) else {
            return .observed
        }
        guard case .interned(let room) = try snapshot.lookup(payload.room), case .interned(let user) = try snapshot.lookup(expected.user) else {
            return .notYet
        }
        if expected.user == device.user, case .known(let meta) = try RoomMetaStore.presence(of: room, in: snapshot) {
            return meta.ownMembership == expected.membership.own ? .observed : .notYet
        }
        let stored = try snapshot.query(MemberMembershipQuery.ofMember, Parameters(room, user)).first?.membership
        return stored == expected.membership.stored ? .observed : .notYet
    }

    /// The same request again.
    package func resumption(of step: MembershipStep) -> Resumption<MembershipStep> {
        .resendCommittedBytes
    }

    /// Membership changes of the room re-check the observation.
    package func watchedChanges(for step: MembershipStep, _ payload: MembershipCommand) -> ObservationWatch {
        .changes([WatchedChange(kind: .membership, scope: .room(payload.room))])
    }
}

/// The steps of `sync.membership`.
package enum MembershipStep: String, IntentStep {
    /// The request.
    case request
}

/// A membership request's response: its effect is what the store shows.
package struct MembershipAnswer: Sendable, Equatable {
    /// An answered request.
    package init() {}
}

/// The membership a change leads to, and whose.
struct MembershipExpectation {
    /// Whose member event.
    let user: UserId
    /// The membership it states.
    let membership: ExpectedMembership

    /// The expectation of `action` by `own`; forget has none.
    init?(_ action: MembershipAction, own: UserId) {
        switch action {
        case .join: (user, membership) = (own, .join)
        case .leave: (user, membership) = (own, .leave)
        case .knock: (user, membership) = (own, .knock)
        case .invite(let target): (user, membership) = (target, .invite)
        case .kick(let target), .unban(let target): (user, membership) = (target, .leave)
        case .ban(let target): (user, membership) = (target, .ban)
        case .forget: return nil
        }
    }
}

/// The membership a change leads to.
enum ExpectedMembership: Sendable, Hashable {
    /// `join`.
    case join
    /// `leave`.
    case leave
    /// `knock`.
    case knock
    /// `invite`.
    case invite
    /// `ban`.
    case ban

    /// The member event's `membership`.
    var wire: String {
        switch self {
        case .join: "join"
        case .leave: "leave"
        case .knock: "knock"
        case .invite: "invite"
        case .ban: "ban"
        }
    }

    /// The `room_member.membership` code.
    var stored: Membership {
        switch self {
        case .join: .join
        case .leave: .leave
        case .knock: .knock
        case .invite: .invite
        case .ban: .ban
        }
    }

    /// The user's own membership it means.
    var own: OwnMembership {
        switch self {
        case .join: .joined
        case .leave: .left
        case .knock: .knocked
        case .invite: .invited
        case .ban: .banned
        }
    }
}

/// One member's indexed membership.
enum MemberMembershipQuery: StoreQuery {
    /// By room and user.
    case ofMember

    /// The room and the user.
    typealias Bindings = Parameters<RoomNid, UserNid>
    /// The membership.
    typealias Row = MemberMembershipRow

    /// The SQL.
    var sql: StaticString { "SELECT membership FROM room_member WHERE room_nid = ?1 AND user_nid = ?2" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One `room_member.membership` column.
struct MemberMembershipRow: Sendable, Equatable, SQLRowDecodable {
    /// The membership.
    let membership: Membership

    /// Decodes column 0.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        membership = try row.code(Membership.self, 0)
    }
}

/// A membership command is the payload of its intent.
extension MembershipCommand: IntentPayload {}

/// Imports `MembershipCommand`: one intent on the room's lane.
struct MembershipHandler: CommandHandler {
    /// The payload.
    typealias Payload = MembershipCommand
    /// Creates the intent; its registry holds `MembershipKind`.
    let creator: IntentCreator

    /// Creates the intent.
    func handle(_ command: ImportedCommand<MembershipCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        _ = try creator.insert(NewIntent<MembershipKind>(command: command.context, payload: command.payload), in: &txn)
    }
}
