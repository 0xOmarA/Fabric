package import FabricAPI
package import FabricCore
package import FabricJSON
internal import FabricProtocol
package import FabricStore
package import FabricWork

/// `sync.verifyOwnMembership` (DC 9.1, 6.10; C49, rooms M3): the targeted read that settles an own-membership
/// mismatch. A `join` or `leave` section that contradicts the stored own membership without an own member event changes
/// nothing (`OwnMembershipMachine`); this intent then reads `GET /rooms/{roomId}/state/m.room.member/{self}` and applies
/// the membership it states as definitive, through `RoomStateIngest.applyOwnMembership(_:room:in:)`, with the epochs,
/// coverage resets and live-end seal a synced transition has. A 404 or 403 (no own member state the user may read)
/// means the user is not in the room: `left`.
///
/// Without it a room the user joined on another device stayed `invited` for good on a server that lazy-loads the
/// user's own member event (found by W13.1's `lazy-everywhere` sweep, PN-S6c): nothing but a later own member event
/// could move it.
///
/// The apply is guarded: it writes only while the room still holds the membership the mismatch saw, so an own member
/// event the stream delivered meanwhile, or an intent's outcome, is never overwritten by an older read. A join that
/// accepts a direct invite queues the `m.direct` edit as the other join paths do (`AcceptedDirectInvites`, DC 9.5).
/// Lane `.independent`, any owner (the agent included), idempotency key `ownMembership:<room>`.
///
/// ```swift
/// try kinds.register(VerifyOwnMembershipKind(sender: coordinator, account: key, user: me, kinds: kinds))
/// _ = try VerifyOwnMembershipKind.enqueue(room, stored: .invited, creator: creator, trace: trace, in: &txn)
/// ```
package struct VerifyOwnMembershipKind: IntentKind {
    /// `sync.verifyOwnMembership`.
    package static var id: IntentKindID { IntentKindID("sync.verifyOwnMembership") }
    /// Must eventually succeed: until it does the room list and every membership-dependent rule read a membership the
    /// server contradicts.
    package static var profile: RetryProfile { .mustSucceed }
    /// The read.
    package static var initialStep: VerifyOwnMembershipStep { .fetch }
    /// Nothing waits for the user.
    package static var userParking: UserParking { .never }
    /// Independent of every lane.
    package static var permittedLanes: Set<LaneKind> { [.independent] }
    /// One payload encoding so far.
    package static var payloadVersions: DeclaredPayloadVersions { .firstOnly }

    /// The coordinator.
    private let sender: any RequestSender
    /// The account the read is sent for.
    private let scope: RequestScope
    /// The user whose member event is read.
    private let user: UserId
    /// Queues the `m.direct` edit of an accepted direct invite.
    private let documents: SharedDocumentImport
    /// How an accepted direct invite stays direct (a guest holds it locally, DC 9.10).
    private let acceptance: DirectAcceptance

    /// A full account's kind reading through `sender` for `account`, whose user is `user`, queuing follow-up edits
    /// through `kinds` (which must hold the shared-document edit kinds).
    package init(sender: any RequestSender, account: AccountKey, user: UserId, kinds: IntentKindRegistry) {
        self.init(sender: sender, account: account, user: user, kinds: kinds, acceptance: .listedInAccountData)
    }

    /// A kind whose accepted direct invites stay direct as `acceptance` says.
    package init(sender: any RequestSender, account: AccountKey, user: UserId, kinds: IntentKindRegistry, acceptance: DirectAcceptance) {
        self.sender = sender
        scope = .account(account)
        self.user = user
        documents = SharedDocumentImport(kinds: kinds)
        self.acceptance = acceptance
    }

    /// Queues the verification of `room`'s own membership, which the store holds as `stored`, unless one is live.
    @discardableResult
    package static func enqueue(
        _ room: RoomId, stored: OwnMembership, creator: IntentCreator, trace: TraceID, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> IntentID {
        let new = NewIntent<VerifyOwnMembershipKind>(
            id: IntentID.random(), payload: VerifyOwnMembershipPayload(room: room, stored: stored),
            key: IdempotencyKey(kind: Self.id, naturalText: "ownMembership:\(room.rawValue)"), source: .internalWork, dependencies: [], trace: trace)
        switch try creator.insert(new, in: &txn) {
        case .inserted(let intent), .alreadyPresent(let intent), .alreadyLive(let intent): return intent
        }
    }

    /// One idempotent read.
    package func placement(of step: VerifyOwnMembershipStep) -> StepPlacement {
        .remote(.idempotent, .response)
    }

    /// Independent.
    package func lane(for payload: VerifyOwnMembershipPayload) -> Lane {
        .independent
    }

    /// No local step.
    package func runLocal(_ step: VerifyOwnMembershipStep, _ payload: VerifyOwnMembershipPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<VerifyOwnMembershipStep, VerifyOwnMembershipPayload>
    {
        .failed(.localFault)
    }

    /// Reads the user's own member event; 404 and 403 are the answer "not in the room".
    package func runRemote(_ step: VerifyOwnMembershipStep, _ payload: VerifyOwnMembershipPayload, trace: TraceID) async throws(RemoteFailure)
        -> OwnMembershipReading
    {
        try await Self.read(payload.room, user: user, sender: sender, scope: scope, priority: .maintenance, trace: trace)
    }

    /// `GET /rooms/{roomId}/state/m.room.member/{user}` as `OwnMembershipReading`: 404 and 403 are "not in the room".
    /// The intent's step and the sync engine's read before a mismatched room's transaction (DC 9.1) share it.
    package static func read(
        _ room: RoomId, user: UserId, sender: any RequestSender, scope: RequestScope, priority: RequestPriority, trace: TraceID
    ) async throws(RemoteFailure) -> OwnMembershipReading {
        let type: EventType
        do {
            type = try EventType("m.room.member")
        } catch {
            throw .classified(.localFault)
        }
        do {
            let received = try await sender.read(
                GetRoomStateWithKey(roomId: room, eventType: type, stateKey: StateKey(user.rawValue), format: nil), scope: scope,
                options: ReadOptions(base: SendOptions(priority: priority, trace: trace)))
            return OwnMembershipReading(content: received.value)
        } catch .rejected(_, status: 404) {
            return .notInRoom
        } catch .rejected(_, status: 403) {
            return .notInRoom
        } catch {
            throw RemoteFailure(error)
        }
    }

    /// Applies the membership read, while the room still holds the membership the mismatch saw.
    package func record(
        _ step: VerifyOwnMembershipStep, _ response: OwnMembershipReading, _ payload: VerifyOwnMembershipPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<VerifyOwnMembershipStep, VerifyOwnMembershipPayload> {
        guard case .interned(let nid) = try txn.lookup(payload.room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: txn),
            meta.ownMembership == payload.stored
        else {
            return .succeeded
        }
        guard let membership = response.decided else {
            return .succeeded
        }
        let listing: DirectListing =
            membership == .joined ? try AcceptedDirectInvites.pendingListing(of: payload.room, account: user, in: txn) : .notNeeded
        let decision = try RoomStateIngest(account: user).applyOwnMembership(membership, room: payload.room, in: &txn)
        try AcceptedDirectInvites.list(listing, after: decision, acceptance: acceptance, documents: documents, trace: TraceID.random(), in: &txn)
        return .succeeded
    }

    /// Never asked: the read returns its outcome as a response.
    package func interpret(_ rejection: ErrorCode, at step: VerifyOwnMembershipStep) -> RejectionMeaning {
        .failure
    }

    /// Never asked: a read is confirmed by its response.
    package func verify(_ step: VerifyOwnMembershipStep, _ payload: VerifyOwnMembershipPayload, trace: TraceID) async
        -> VerificationOutcome<OwnMembershipReading>
    {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: VerifyOwnMembershipStep, _ payload: VerifyOwnMembershipPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// A read is simply read again.
    package func resumption(of step: VerifyOwnMembershipStep) -> Resumption<VerifyOwnMembershipStep> {
        .resendCommittedBytes
    }
}

/// The step of `sync.verifyOwnMembership`.
package enum VerifyOwnMembershipStep: String, IntentStep {
    /// `GET /rooms/{roomId}/state/m.room.member/{self}`.
    case fetch
}

/// What the read of the own member event said.
package enum OwnMembershipReading: Sendable, Equatable {
    /// The own membership the reading decides, `nil` when it decides nothing (`unreadable`).
    package var decided: OwnMembership? {
        switch self {
        case .member(let membership): membership
        case .notInRoom: .left
        case .unreadable: nil
        }
    }

    /// The member event's content names this membership.
    case member(OwnMembership)
    /// No own member state the user may read (404, 403): the user is not in the room.
    case notInRoom
    /// The content names no membership the spec defines: nothing is decided.
    case unreadable

    /// The reading of a member event's content.
    init(content: JSONValue) {
        guard case .object(let object) = content, case .string(let raw) = object["membership"],
            let membership = OwnMembershipMachine.membership(of: MembershipState(wireValue: raw))
        else {
            self = .unreadable
            return
        }
        self = .member(membership)
    }
}

/// The persisted state of one `sync.verifyOwnMembership` intent.
package struct VerifyOwnMembershipPayload: IntentPayload {
    /// The room.
    package let room: RoomId
    /// The own membership the store held when the mismatch was seen; the read applies only while it still holds.
    package let stored: OwnMembership

    /// A payload from its parts.
    package init(room: RoomId, stored: OwnMembership) {
        self.room = room
        self.stored = stored
    }

    /// Decodes `{room, stored}`, `stored` being the membership's persisted code.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        let code = try json.decode(Int64.self, at: "stored")
        guard let stored = OwnMembership(rawValue: code) else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "sync.verifyOwnMembership.stored")))
        }
        self.stored = stored
    }

    /// Encodes `{room, stored}`.
    package func jsonValue() -> JSONValue {
        ["room": room.jsonValue(), "stored": .number(JSONNumber(stored.rawValue))]
    }
}
