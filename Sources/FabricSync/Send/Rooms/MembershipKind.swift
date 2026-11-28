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
/// shows it (`observation(30 s)`), else by reading the member event back (C50). Either confirmation also counts a
/// membership that can only have followed the accepted change (an invited user who already joined), so a target who
/// moves on before the store shows the change does not send it again into the server's refusal, whose failed head would
/// hold the room's lane (C54; `MembershipExpectation`). Forget needs no observation. A join
/// that accepts a direct invite queues the `m.direct` edit that keeps the room direct (`AcceptedDirectInvites`).
///
/// "Already in that membership" (backbone 4.5) is not a code servers send: tuwunel rejects a kick of a user who
/// has left, an unban of one who is not banned and an invite of a banned user alike with `M_FORBIDDEN`, the code
/// of a missing power level too. So `runRemote` answers a definitive rejection by reading the member event back:
/// when it already states the requested membership the request is done (a retry after a lost response whose
/// effect happened), otherwise the server's rejection stands. `interpret` therefore only sees real failures.
///
/// A guest's variant (`MembershipRoute.guest`, DC 9.10): `guest_access.md` lists only `POST /rooms/{roomId}/join` (no
/// `via` servers) and the state write, so a join goes by room ID, and an invite, removal, ban or unban is the member
/// event written through `PUT /rooms/{roomId}/state/m.room.member/{userId}` with the target's new membership (`invite`,
/// `leave` for a removal or an unban, `ban`) and the reason; the read-back and the echo are the member event's, as for a
/// member. An accepted direct invite is held locally (`direct_held`). Knock and forget are not offered to a guest; a
/// command that arrives anyway reaches the coordinator's guest rule. A guest's join answered 502 ends at once as the
/// permanent failure the engine records as `M_UNKNOWN` (ES 1.4.7's row "a 502 or `M_UNKNOWN` answer whose server had no
/// one to ask"): the guest joins by room ID without `via` servers, so a 502 is its server saying it found no one to join
/// through (tuwunel's "No server available to assist in joining."), which no retry changes; the window words it
/// "<server> can't reach this room from a guest account." (`GuestJoinFailure`). A member's 502 is retried as before.
///
/// A member's join and knock by room ID carry their resident servers under the one query parameter name the account's
/// server reads (CR-W14-24, N05; `JoinRouting`): `via` when the versions the server advertised (as the store last
/// recorded them, read at each request) include v1.12 or later, `server_name` otherwise, and the spec-minimum
/// `server_name` while they are not known. Every caller that joins or knocks (the directory, links, the invite bar, the
/// successor and predecessor joins of a room upgrade) sends through this kind, so the rule holds on every path.
///
/// ```swift
/// try kinds.register(MembershipKind(device: own, sender: coordinator, kinds: kinds, route: .member, versions: StoredServerVersions(readers: readers)))
/// ```
package struct MembershipKind: IntentKind {
    /// `sync.membership`.
    package static let id = IntentKindID("sync.membership")
    /// The user sees it.
    package static let profile = RetryProfile.userVisible
    /// The only step.
    package static let initialStep = MembershipStep.request
    /// Only the hour without a connection waits for the user: an act made offline that waited an hour is held, never
    /// done by itself (audit row 14, DESIGN 3.12.3).
    package static let userParking = UserParking.mayPark
    /// Held after an hour without a connection, as the person's messages are.
    package static func connectivityBound(on lane: LaneKind) -> ConnectivityBound? {
        ConnectivityBounds.personsAct
    }
    /// The room's lane.
    package static let permittedLanes: Set<LaneKind> = [.room]
    /// Version 2 adds a join's first message (`MembershipCommand`); version 1 payloads read unchanged, and a build that
    /// knows only version 1 never joins without sending it (backbone 4.2).
    package static let payloadVersions = DeclaredPayloadVersions(oldestReadable: 1, current: 2)

    /// The device the request is sent for.
    private let device: OwnDevice
    /// The request coordinator.
    private let sender: any RequestSender
    /// Queues the `m.direct` edit of an accepted direct invite.
    private let documents: SharedDocumentImport
    /// Queues a join's first message.
    private let firstMessages: FirstMessageSends
    /// Which endpoints carry the changes.
    private let route: MembershipRoute
    /// The versions the account's server advertised, which name the parameter a join's or knock's servers travel under.
    private let versions: any SupportedVersionsReading

    /// A kind sending for `device` through `sender` along `route`, queuing follow-up edits through `kinds` (which must
    /// hold the shared-document edit kinds), routing joins and knocks by the server's advertised `versions`.
    package init(device: OwnDevice, sender: any RequestSender, kinds: IntentKindRegistry, route: MembershipRoute, versions: any SupportedVersionsReading) {
        self.device = device
        self.sender = sender
        documents = SharedDocumentImport(kinds: kinds)
        firstMessages = FirstMessageSends(creator: IntentCreator(kinds: kinds))
        self.route = route
        self.versions = versions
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

    /// The membership request; a definitive rejection is answered by `afterRejection`, which tells an effect that
    /// already holds from a real refusal, except a refusal of a guest's token (`M_GUEST_ACCESS_FORBIDDEN`), after which no
    /// effect can hold and nothing is read back (ES 1.3.7).
    package func runRemote(_ step: MembershipStep, _ payload: MembershipCommand, trace: TraceID) async throws(RemoteFailure) -> MembershipAnswer {
        do {
            return MembershipAnswer(answeredAt: try await request(payload, trace: trace))
        } catch .rejected(let kind, let status) where kind != .guestAccessForbidden {
            return try await afterRejection(.rejected(kind, status: status), payload, trace: trace)
        } catch .serverUnavailable(status: 502) where Self.hadNoOneToAsk(route: route, action: payload.action) {
            throw .classified(.permanent)
        } catch {
            throw RemoteFailure(error)
        }
    }

    /// Whether a 502 answer means the server had no one to ask for the room (ES 1.4.7): a guest's join, which goes by
    /// room ID without `via` servers, so its server could only have answered that it found no server to join through.
    private static func hadNoOneToAsk(route: MembershipRoute, action: MembershipAction) -> Bool {
        switch (route, action) {
        case (.guest, .join): true
        case (.guest, _), (.member, _): false
        }
    }

    /// Sends the request of `payload.action`; the server's `Date` of its answer.
    private func request(_ payload: MembershipCommand, trace: TraceID) async throws(NetworkFailure) -> Knowledge<ServerInstant> {
        let room = payload.room
        let reason = payload.reason.text
        if case .guest = route {
            switch payload.action {
            case .join:
                return try await answered(JoinRoomById(roomId: room, request: JoinRoomByIdRequest(reason: reason)), trace: trace)
            case .invite(let user):
                return try await writeMember(user, membership: "invite", reason: reason, room: room, trace: trace)
            case .kick(let user), .unban(let user):
                return try await writeMember(user, membership: "leave", reason: reason, room: room, trace: trace)
            case .ban(let user):
                return try await writeMember(user, membership: "ban", reason: reason, room: room, trace: trace)
            case .leave, .knock, .forget:
                break
            }
        }
        switch payload.action {
        case .join(let via):
            let servers = JoinRouting(servers: via, advertised: await versions.supportedVersions())
            return try await answered(JoinRoom(roomIdOrAlias: .room(room), servers: servers, request: JoinRoomRequest(reason: reason)), trace: trace)
        case .leave:
            return try await answered(LeaveRoom(roomId: room, request: LeaveRoomRequest(reason: reason)), trace: trace)
        case .invite(let user):
            return try await answered(InviteUser(roomId: room, request: InviteUserRequest(userId: user, reason: reason)), trace: trace)
        case .kick(let user):
            return try await answered(Kick(roomId: room, request: KickRequest(userId: user, reason: reason)), trace: trace)
        case .ban(let user):
            return try await answered(Ban(roomId: room, request: BanRequest(userId: user, reason: reason)), trace: trace)
        case .unban(let user):
            return try await answered(Unban(roomId: room, request: UnbanRequest(userId: user, reason: reason)), trace: trace)
        case .knock(let via):
            let servers = JoinRouting(servers: via, advertised: await versions.supportedVersions())
            return try await answered(KnockRoom(roomIdOrAlias: .room(room), servers: servers, request: KnockRoomRequest(reason: reason)), trace: trace)
        case .forget:
            return try await answered(ForgetRoom(roomId: room), trace: trace)
        }
    }

    /// Sends `request` for the account; the server's `Date` of its answer.
    private func answered<Request: Endpoint>(_ request: Request, trace: TraceID) async throws(NetworkFailure) -> Knowledge<ServerInstant> {
        try await sender.send(request, scope: device.scope, options: SendOptions(trace: trace)).serverDate
    }

    /// A guest's change of another member's membership: the member event through the listed state write (DC 9.10); the
    /// server's `Date` of its answer.
    private func writeMember(_ user: UserId, membership: String, reason: String?, room: RoomId, trace: TraceID) async throws(NetworkFailure)
        -> Knowledge<ServerInstant>
    {
        guard let type = try? EventType("m.room.member") else {
            throw .localFault(.unclassifiedTransportOutcome)
        }
        var content = JSONObject(members: [JSONObject.Member(key: "membership", value: .string(membership))])
        if let reason {
            content["reason"] = .string(reason)
        }
        return try await sender.send(
            SetRoomStateWithKey(roomId: room, eventType: type, stateKey: StateKey(user.rawValue), content: content), scope: device.scope,
            options: SendOptions(trace: trace)
        ).serverDate
    }

    /// Settles a definitive rejection (backbone 4.5): the member event already stating the requested membership, or
    /// one that satisfies the change whatever came before (a removed user now banned), means the effect exists, so the
    /// request is done; one that states another membership leaves the server's rejection standing, since after a
    /// refusal it may be where the target always was (`MembershipExpectation`, `.refused`). A read-back that fails transiently is retried under the same policy (the request goes
    /// out again and is answered the same way); one the server refuses leaves the original rejection. Forget has
    /// no membership to read back, so its rejection always stands.
    private func afterRejection(_ failure: NetworkFailure, _ payload: MembershipCommand, trace: TraceID) async throws(RemoteFailure)
        -> MembershipAnswer
    {
        let rejection = RemoteFailure(failure)
        guard MembershipExpectation(payload.action, own: device.user) != nil else {
            throw rejection
        }
        switch await readBack(payload, after: .refused, trace: trace) {
        case .present(let answer): return answer
        case .absent, .indeterminate(.permanent): throw rejection
        case .indeterminate(let readBack): throw .classified(readBack)
        }
    }

    /// Applies the user's own change at once, then waits for the store to show the change. A join that accepts a
    /// direct invite queues the `m.direct` edit listing the room under its inviter (DC 9.5), read before the join
    /// deletes the invite, and a join that carries a first message queues its send behind the join on the room's lane
    /// (`FirstMessageSends`, agent access 15.8). A forget the server accepted ends the room's hold in the list (DC 10.5) and schedules the
    /// room's local history for deletion by the compaction job (DC 16 "Forgotten rooms"); the user confirmed the
    /// forget where the command was submitted (backbone 5.4).
    package func record(_ step: MembershipStep, _ response: MembershipAnswer, _ payload: MembershipCommand, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<MembershipStep, MembershipCommand>
    {
        let ingest = RoomStateIngest(account: device.user)
        switch payload.action {
        case .join:
            let listing = try AcceptedDirectInvites.pendingListing(of: payload.room, account: device.user, in: txn)
            let invite = try InviteJoins.pendingInvite(of: payload.room, in: txn)
            let decision = try ingest.applyOwnMembership(.joined, room: payload.room, in: &txn)
            try AcceptedDirectInvites.list(listing, after: decision, acceptance: route.acceptance, documents: documents, trace: TraceID.random(), in: &txn)
            try InviteJoins.report(invite, room: payload.room, after: decision, at: response.answeredAt, in: &txn)
            if let message = payload.firstMessage {
                try firstMessages.queue(message, in: payload.room, in: &txn)
            }
        case .leave: _ = try ingest.applyOwnMembership(.left, room: payload.room, in: &txn)
        case .knock: _ = try ingest.applyOwnMembership(.knocked, room: payload.room, in: &txn)
        case .forget:
            try HeldRooms.release(payload.room, in: &txn)
            try ForgottenRooms.schedule(payload.room, in: &txn)
            return .succeeded
        case .invite, .kick, .ban, .unban: break
        }
        return .awaitObservation(.request, payload)
    }

    /// An agent's change is taken off the room's lane when it fails for good, and its refused answer to an invitation
    /// dismisses the invitation locally (`AgentCommandFailures`); the user's own change waits for the user (C54).
    package func failing(_ payload: MembershipCommand, because reason: TerminalReason, in txn: inout WriteTransaction) throws(StoreFailure)
        -> FailureHandling
    {
        try AgentCommandFailures.handling(of: payload, because: reason, in: &txn)
    }

    /// Every rejection that reaches the engine is a real failure: one whose effect already holds was answered in
    /// `runRemote` after reading the member event back, because the code alone (`M_FORBIDDEN`) cannot tell the two
    /// apart.
    package func interpret(_ rejection: ErrorCode, at step: MembershipStep) -> RejectionMeaning {
        .failure
    }

    /// Reads the member event back at the observation deadline, after the server accepted the change: present when it
    /// states a membership that shows the change holding (`MembershipExpectation`), the target having moved on included.
    package func verify(_ step: MembershipStep, _ payload: MembershipCommand, trace: TraceID) async -> VerificationOutcome<MembershipAnswer> {
        await readBack(payload, after: .accepted, trace: trace)
    }

    /// Reads the target's member event: present when its membership shows the change holding after `answer`; a missing
    /// event reads as `leave` (the user never held a membership there), except the account's own after a refusal: a server
    /// hides a room's state from a user it holds only invited, so a refused decline would read as done and its invitation
    /// vanish while the server still holds it (N28L-9). The refusal stands instead.
    private func readBack(_ payload: MembershipCommand, after answer: MembershipServerAnswer, trace: TraceID) async
        -> VerificationOutcome<MembershipAnswer>
    {
        guard let expected = MembershipExpectation(payload.action, own: device.user) else {
            return .present(MembershipAnswer(answeredAt: .unknown(.notReportedByServer)))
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
            guard answer == .accepted || expected.user != device.user else {
                return .absent
            }
            return expected.isHeld(by: .leave, after: answer) ? .present(MembershipAnswer(answeredAt: .unknown(.notReportedByServer))) : .absent
        } catch {
            return .indeterminate(error.failureClass ?? .outcomeUnknown)
        }
        guard case .object(let content) = received.value, case .string(let wire) = content["membership"],
            let membership = ExpectedMembership(wire: wire), expected.isHeld(by: membership, after: answer)
        else {
            return .absent
        }
        return .present(MembershipAnswer(answeredAt: received.serverDate))
    }

    /// Observed once the store shows a membership that shows the change holding after the server accepted it
    /// (`MembershipExpectation`: an invited user the store already shows joined counts). The user's own membership is
    /// read from the room's row, which
    /// `record` already wrote; it never waits for the user to be interned, which happens only when a member event
    /// naming them is stored (a knock on a room never synced stores none).
    package func isObserved(_ step: MembershipStep, _ payload: MembershipCommand, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        guard let expected = MembershipExpectation(payload.action, own: device.user) else {
            return .observed
        }
        guard case .interned(let room) = try snapshot.lookup(payload.room) else {
            return .notYet
        }
        if expected.user == device.user, case .known(let meta) = try RoomMetaStore.presence(of: room, in: snapshot) {
            return expected.isHeld(by: ExpectedMembership(own: meta.ownMembership), after: .accepted) ? .observed : .notYet
        }
        guard case .interned(let user) = try snapshot.lookup(expected.user),
            let stored = try snapshot.query(MemberMembershipQuery.ofMember, Parameters(room, user)).first?.membership,
            let membership = ExpectedMembership(stored: stored)
        else {
            return .notYet
        }
        return expected.isHeld(by: membership, after: .accepted) ? .observed : .notYet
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

/// Which endpoints carry a membership change (DC 12.1, 9.10).
package enum MembershipRoute: Sendable, Equatable {
    /// `/join/{roomIdOrAlias}` with `via` or `server_name` (`JoinRouting`), `/invite`, `/kick`, `/ban`, `/unban`: a full
    /// account.
    case member
    /// `/rooms/{roomId}/join` and the member event's state write: a guest.
    case guest

    /// How an accepted direct invite stays direct.
    var acceptance: DirectAcceptance {
        switch self {
        case .member: .listedInAccountData
        case .guest: .heldLocally
        }
    }
}

/// The steps of `sync.membership`.
package enum MembershipStep: String, IntentStep {
    /// The request.
    case request
}

/// A membership request's response: its effect is what the store shows, and the server's `Date` of the answer dates an
/// own join for EI's history bundles (EI 1.30).
package struct MembershipAnswer: Sendable, Equatable {
    /// The server's `Date` of the answer (or of the member event read back); unknown when the answer had none.
    package let answeredAt: Knowledge<ServerInstant>

    /// An answer received at `answeredAt`.
    package init(answeredAt: Knowledge<ServerInstant>) {
        self.answeredAt = answeredAt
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
///
/// A change of the user's own membership (join, leave or a declined invite, knock) first dismisses the room's
/// membership changes that failed for good: a failed head holds its serial lane until the user retries or cancels it
/// (backbone 4.4, C54), and the user's newer choice supersedes them. So a guest whose Accept the server refused because
/// the room does not allow guests can still Decline, from the window or the notification (ES 1.4.7, PN 1.3.7), the
/// refusal's `responseNotSent` alert is withdrawn with it, and a join tried again later is not queued behind the
/// refused one forever.
///
/// The user's own leave also withdraws the room's attachments that are still on their way, as Cancel Upload does
/// (`QueueEditing.cancel`): the engine closes an upload on the wire, a message whose file already reached the server stays
/// as the notice that says so, and the leave no longer waits on the room's lane behind uploads that were for a
/// conversation the user is leaving. A message whose event's bytes are frozen still goes first, as the queue's order has
/// it, and so does any other message: it carries no transfer.
///
/// An invite to a room the store knows is encrypted creates, in the same transaction, the history share the spec has
/// the inviter send before inviting (EI 1.30; spec "Sharing room keys for past messages"), and the invite depends on it
/// with `mustAttemptFirst`, so a share that fails never blocks the invite (D7). None is created for a guest (D15), for
/// any other action, in a room not known to be encrypted, or when the room's history visibility is known to keep its
/// history from new members (`HistorySharingRule`; the share would end without a bundle anyway).
struct MembershipHandler: CommandHandler {
    /// The payload.
    typealias Payload = MembershipCommand
    /// Creates the intents; its registry holds `MembershipKind` and, for a full account, `ShareHistoryKind`.
    let creator: IntentCreator
    /// Dismisses the failed membership changes a leave supersedes.
    let control: IntentControl
    /// The account's user, whose view of the room's state decides the share.
    let account: UserId
    /// Whether an invite shares the room's history.
    let history: InviteHistorySharing
    /// Withdraws the attachments a leave leaves behind.
    let queue: QueueEditing

    /// Creates the intent, after dismissing the failed membership changes of the room an own change supersedes and
    /// after creating the history share an invite depends on.
    func handle(_ command: ImportedCommand<MembershipCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        if command.payload.action.changesOwnMembership {
            for bytes in try txn.query(FailedMembershipQuery.onLane, LaneKey.room(command.payload.room).encoded) {
                guard let id = try? IntentID(bytes: bytes) else {
                    continue
                }
                _ = try control.cancel(id, in: &txn)
            }
        }
        if case .leave = command.payload.action {
            try withdrawAttachments(of: command.payload.room, in: &txn)
        }
        let dependencies = try historyShare(for: command.payload, in: &txn)
        _ = try creator.insert(
            NewIntent<MembershipKind>(command: command.context, payload: command.payload, dependencies: dependencies), in: &txn)
    }

    /// Cancels every media message of `room` still on its way, as the user's Cancel Upload does.
    private func withdrawAttachments(of room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .interned(let nid) = try txn.lookup(room) else {
            return
        }
        var attachments: [TransactionId] = []
        for row in try txn.query(OutgoingRoomQuery.ofRoom, nid) {
            let record = try row.record(in: txn)
            switch (record.kind, record.phase) {
            case (.media, .queued), (.media, .waiting), (.media, .uploading): attachments.append(record.transaction)
            default: continue
            }
        }
        for item in attachments {
            try queue.cancel(item, in: &txn)
        }
    }

    /// The dependency on a new history share when `payload` invites someone to an encrypted room whose history may be
    /// shared; none otherwise.
    private func historyShare(for payload: MembershipCommand, in txn: inout WriteTransaction) throws(StoreFailure) -> [IntentDependency] {
        guard case .bundleBeforeInvite = history, case .invite(let invitee) = payload.action, case .interned(let nid) = try txn.lookup(payload.room),
            case .encrypted = try RoomEncryptionStore.encryption(of: nid, in: txn)
        else {
            return []
        }
        let visibility = try RoomFacts(account: account).historyVisibility(of: payload.room, in: txn)
        if case .known = visibility, case .notShared = HistorySharingRule.sessions(under: visibility) {
            return []
        }
        let share = try HistorySharing(creator: creator).share(payload.room, with: invitee, in: &txn)
        return [IntentDependency(target: share, kind: .mustAttemptFirst)]
    }
}
