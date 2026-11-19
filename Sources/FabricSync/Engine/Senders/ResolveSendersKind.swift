package import FabricAPI
package import FabricCore
package import FabricJSON
internal import FabricProtocol
package import FabricStore
package import FabricWork

/// `sync.resolveSenders` (DC 9.3, 12.1): resolves the senders a partially loaded room placed without a member event,
/// so every surface renders their names (attack R2-PERFORMANCE-02).
///
/// For a room whose joined-count hint is at most 500, one `GET /members?at=<stored token>` makes the room's member
/// list complete (after which non-lazy deltas keep it complete, DC 6.7); the apply checks that the room's
/// `room_epoch` and `live_gap_seq` are unchanged since the request (no reset, no non-contiguous batch) and that its member
/// coverage was last written before it (`MemberCapture.admits`), else it plans again. For a larger room, and while a
/// stream delta of the room is being applied in state parts (`MemberFetchPlan.planned`), each pending sender is read with
/// `GET /state/m.room.member/{user}?format=event`.
/// A found member event is current state, written with the stream-wins rule (a key the stream wrote after the
/// request keeps the stream's value); a server that ignores `format` returns only the content, which is display
/// knowledge for `member_profile_seen`; 404 records `notMember`. Lane `.independent`, profile `userVisible`, never
/// parks, any owner (the agent included); idempotency key `senders:<room>`.
///
/// ```swift
/// try kinds.register(ResolveSendersKind(sender: coordinator, account: key))
/// ```
package struct ResolveSendersKind: IntentKind {
    /// `sync.resolveSenders`.
    package static var id: IntentKindID { IntentKindID("sync.resolveSenders") }
    /// The user sees raw IDs until it succeeds.
    package static var profile: RetryProfile { .userVisible }
    /// The first step.
    package static var initialStep: ResolveSendersStep { .plan }
    /// Nothing waits for the user.
    package static var userParking: UserParking { .never }
    /// Independent of every lane.
    package static var permittedLanes: Set<LaneKind> { [.independent] }
    /// One payload encoding so far.
    package static var payloadVersions: DeclaredPayloadVersions { .firstOnly }

    /// The rooms whose member list is fetched whole rather than per sender.
    package static let wholeListLimit: Int64 = 500

    /// The coordinator.
    private let sender: any RequestSender
    /// The account the reads are sent for.
    private let scope: RequestScope

    /// The account user's server, which alone may be asked for a mentioned nonmember's profile.
    private let ownServer: ServerName?

    /// A kind reading through `sender` for `account`.
    package init(sender: any RequestSender, account: AccountKey, ownServer: ServerName? = nil) {
        self.sender = sender
        self.ownServer = ownServer
        scope = .account(account)
    }

    /// Queues the resolution of `room`'s pending senders unless one is live.
    package static func enqueue(_ room: RoomId, creator: IntentCreator, trace: TraceID, in txn: inout WriteTransaction) throws(StoreFailure)
        -> IntentID
    {
        let id = IntentID.random()
        let new = NewIntent<ResolveSendersKind>(
            id: id, payload: ResolveSendersPayload(room: room, progress: .planning),
            key: IdempotencyKey(kind: Self.id, naturalText: "senders:\(room.rawValue)"), source: .internalWork, dependencies: [], trace: trace)
        switch try creator.insert(new, in: &txn) {
        case .inserted(let intent), .alreadyPresent(let intent), .alreadyLive(let intent): return intent
        }
    }

    /// The reads are remote; planning is local.
    package func placement(of step: ResolveSendersStep) -> StepPlacement {
        switch step {
        case .plan: .local(.ordinary)
        case .fetchMembers, .fetchSender, .fetchProfile: .remote(.idempotent, .response)
        }
    }

    /// Independent.
    package func lane(for payload: ResolveSendersPayload) -> Lane {
        .independent
    }

    /// `plan`: the whole member list for a small room, the next pending sender otherwise; done when none is pending.
    package func runLocal(_ step: ResolveSendersStep, _ payload: ResolveSendersPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<ResolveSendersStep, ResolveSendersPayload>
    {
        guard case .plan = step, case .interned(let nid) = try txn.lookup(payload.room),
            let next = try SenderLookups.pending(of: nid, limit: 1, in: txn).first
        else {
            return .succeeded
        }
        if next.outcome == .mentionedNonMember {
            return .next(.fetchProfile, payload.at(.localProfile(next.user)))
        }
        let joined = try txn.query(SenderJoinedHintQuery.ofRoom, nid).first?.joined
        if let joined, joined <= Self.wholeListLimit, let plan = try MemberFetchPlan.planned(nid, in: txn) {
            return .next(.fetchMembers, payload.at(.members(plan)))
        }
        return .next(.fetchSender, payload.at(.sender(SenderFetchPlan(user: next.user, issuedAt: try PendingCommit.read(in: txn)))))
    }

    /// The two reads.
    package func runRemote(_ step: ResolveSendersStep, _ payload: ResolveSendersPayload, trace: TraceID) async throws(RemoteFailure)
        -> SenderResponse
    {
        let options = ReadOptions(base: SendOptions(priority: .visible, trace: trace))
        switch (step, payload.progress) {
        case (.fetchMembers, .members(let plan)):
            do {
                let received = try await sender.read(GetMembersByRoom(roomId: payload.room, at: plan.at?.rawValue), scope: scope, options: options)
                return .members(received.value.chunk ?? [])
            } catch {
                throw RemoteFailure(error)
            }
        case (.fetchSender, .sender(let plan)):
            do {
                let endpoint = GetRoomStateWithKey(
                    roomId: payload.room, eventType: try MemberStateKey.type(), stateKey: MemberStateKey.key(plan.user), format: .event)
                return .member(try await sender.read(endpoint, scope: scope, options: options).value)
            } catch .rejected(_, status: 404) {
                return .notMember
            } catch {
                throw RemoteFailure(error)
            }
        case (.fetchProfile, .localProfile(let user)):
            guard user.server == ownServer else {
                return .localProfile(nil)
            }
            do {
                let profile = try await sender.read(GetUserProfile(userId: user), scope: scope, options: options).value
                return .localProfile(profile.displayname)
            } catch .rejected(_, status: 404), .rejected(_, status: 403) {
                return .localProfile(nil)
            } catch {
                throw RemoteFailure(error)
            }
        default:
            throw .classified(.localFault)
        }
    }

    /// Writes what a read found, then plans again.
    package func record(
        _ step: ResolveSendersStep, _ response: SenderResponse, _ payload: ResolveSendersPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<ResolveSendersStep, ResolveSendersPayload> {
        let nid = try txn.intern(payload.room)
        switch (response, payload.progress) {
        case (.members(let events), .members(let plan)):
            guard try MemberCapture.admits(plan.capture, issuedAt: plan.issuedAt, room: nid, in: txn) else {
                return .next(.plan, payload.at(.planning))
            }
            try SenderWrites.members(events, room: payload.room, nid: nid, issuedAt: plan.issuedAt, in: &txn)
            try RoomMetaStore.updateMemberCoverage(
                .complete(asOf: try PendingCommit.read(in: txn)), commit: try PendingCommit.read(in: txn), room: payload.room, nid: nid, in: &txn)
            try SenderLookups.settleAll(room: nid, in: &txn)
        case (.member(let value), .sender(let plan)):
            try SenderWrites.member(value, user: plan.user, room: payload.room, nid: nid, issuedAt: plan.issuedAt, in: &txn)
            try SenderLookups.record(.resolved, user: plan.user, room: nid, in: &txn)
        case (.notMember, .sender(let plan)):
            try SenderLookups.record(.notMember, user: plan.user, room: nid, in: &txn)
        case (.localProfile(let name), .localProfile(let user)):
            if let name {
                let content: JSONValue = ["displayname": .string(name)]
                try txn.execute(
                    LocalMentionProfileWrite.insert, Parameters(nid, try txn.intern(user), content.encoded()),
                    effect: .changes([.membership: [.room(payload.room), .user(user)]]))
            }
            try SenderLookups.record(.resolved, user: user, room: nid, in: &txn)
        default:
            return .failed(.localFault)
        }
        return .next(.plan, payload.at(.planning))
    }

    /// Never asked: the reads return their outcomes as responses.
    package func interpret(_ rejection: ErrorCode, at step: ResolveSendersStep) -> RejectionMeaning {
        .failure
    }

    /// Never asked: reads are confirmed by their responses.
    package func verify(_ step: ResolveSendersStep, _ payload: ResolveSendersPayload, trace: TraceID) async -> VerificationOutcome<SenderResponse> {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: ResolveSendersStep, _ payload: ResolveSendersPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// A read is simply read again.
    package func resumption(of step: ResolveSendersStep) -> Resumption<ResolveSendersStep> {
        .resendCommittedBytes
    }
}

/// The steps of `sync.resolveSenders`.
package enum ResolveSendersStep: String, IntentStep {
    /// Chooses the next read, or ends.
    case plan
    /// `GET /rooms/{roomId}/members?at=`.
    case fetchMembers
    /// `GET /rooms/{roomId}/state/m.room.member/{userId}?format=event`.
    case fetchSender
    /// The local nonmember's profile on this account's server.
    case fetchProfile
}

/// What a read returned.
package enum SenderResponse: Sendable {
    /// The room's member events.
    case members([ReceivedEvent])
    /// One member event, or only its content from a server that ignores `format`.
    case member(JSONValue)
    /// The user is not a member (404).
    case notMember
    /// The local profile's display name, if the server shares it.
    case localProfile(String?)
}

/// The writes of resolved senders.
private enum SenderWrites {
    /// Writes the member events of `room` among `events` as current state, stream keys winning.
    static func members(_ events: [ReceivedEvent], room: RoomId, nid: RoomNid, issuedAt: CommitSeq, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let context = try Self.context(room: room, nid: nid, issuedAt: issuedAt, in: txn)
        for event in events {
            guard case .valid(let valid, _) = event.event, valid.room == room, valid.type.rawValue == "m.room.member",
                case .item(let item) = StateItem.reading(event.event, room: room)
            else {
                continue
            }
            _ = try RoomStateWriter.write(item, as: .snapshot, context: context, in: &txn)
        }
    }

    /// Writes one member answer: an event is current state; content alone is display knowledge.
    static func member(_ value: JSONValue, user: UserId, room: RoomId, nid: RoomNid, issuedAt: CommitSeq, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let bytes = value.encoded()
        guard let root = try? RawJSON(bytes: bytes).document().root else {
            return
        }
        if root["event_id"] != nil, case .valid = TimelineEvent.decode(root, room: .container(room)),
            case .item(let item) = StateItem.reading(TimelineEvent.decode(root, room: .container(room)), room: room)
        {
            _ = try RoomStateWriter.write(item, as: .snapshot, context: try context(room: room, nid: nid, issuedAt: issuedAt, in: txn), in: &txn)
            return
        }
        try txn.execute(
            ContentOnlyProfile.upsert, Parameters(nid, try txn.intern(user), bytes), effect: .changes([.membership: [.room(room), .user(user)]]))
    }

    /// The write context of a fetched member key: stream keys written after `issuedAt` win.
    private static func context(room: RoomId, nid: RoomNid, issuedAt: CommitSeq, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> StateWriteContext
    {
        StateWriteContext(
            room: room, nid: nid, commit: try PendingCommit.read(in: txn), rules: try StateValidationRules.stored(room: nid, in: txn),
            protection: .streamWins(issuedAt: issuedAt), arrival: .fetchedById, evidence: .stateEndpointEvent)
    }
}

/// `m.room.member` as a request's type and key.
private enum MemberStateKey {
    /// The type.
    static func type() throws(NetworkFailure) -> EventType {
        do {
            return try EventType("m.room.member")
        } catch {
            throw .localFault(.unclassifiedTransportOutcome)
        }
    }

    /// The state key of `user`.
    static func key(_ user: UserId) -> StateKey {
        StateKey(user.rawValue)
    }
}

/// A content-only member answer as display knowledge (a sender's lookup, a search result's sender asked for).
enum ContentOnlyProfile: StoreStatement {
    /// The upsert, with no event.
    case upsert

    /// Room, user, content bytes.
    typealias Bindings = Parameters<RoomNid, UserNid, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO member_profile_seen (room_nid, user_nid, content, event_nid, seen_commit)
        VALUES (?1, ?2, ?3, NULL, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        ON CONFLICT (room_nid, user_nid) DO UPDATE SET content = excluded.content, event_nid = NULL, seen_commit = excluded.seen_commit
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A name-only profile can never overwrite a room member's display knowledge.
private enum LocalMentionProfileWrite: StoreStatement {
    /// Inserts the local profile if there is no member record.
    case insert

    /// Room, user and name-only profile content.
    typealias Bindings = Parameters<RoomNid, UserNid, [UInt8]>

    /// Inserts only when the store has neither membership nor display knowledge for the user.
    var sql: StaticString {
        """
        INSERT INTO member_profile_seen (room_nid, user_nid, content, event_nid, seen_commit)
        SELECT ?1, ?2, ?3, NULL, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1)
        WHERE NOT EXISTS (SELECT 1 FROM room_member WHERE room_nid = ?1 AND user_nid = ?2)
        ON CONFLICT (room_nid, user_nid) DO NOTHING
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A room's joined-count hint, when the server sent one.
private struct SenderJoinedHint: Sendable, SQLRowDecodable {
    /// The hint.
    let joined: Int64?

    /// Decodes `joined_count`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        joined = try row.optionalInt64(0)
    }
}

/// Reads a room's joined-count hint.
private enum SenderJoinedHintQuery: StoreQuery {
    /// One room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The hint.
    typealias Row = SenderJoinedHint

    /// The SQL.
    var sql: StaticString { "SELECT joined_count FROM server_hint WHERE room_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
