package import FabricAPI
package import FabricCore
package import FabricJSON
internal import FabricProtocol
package import FabricStore
package import FabricWork

/// `sync.unignoreMembership` (DC 9.9 "Ignored users"): after the account stops ignoring a person, finds which of the
/// joined rooms whose member list the store holds only in part they are in, and queues `sync.unignoreRefetch` for those
/// rooms alone.
///
/// A room where the store holds any member event of the person needs no question: the unignore queues its refetch at
/// once. The rooms this kind asks about are the rest of the rooms with a partial member list (lazily loaded members,
/// DC 9.3), where the person may be a member the store never saw. Their state events were never withheld (the server
/// sends an ignored person's state, `ignore_users.md`), so a person who joined or left one of them while ignored left a
/// member event in the store; what remains unknown is only whether they were already in such a room and still are,
/// which is exactly the rooms the two accounts share now.
///
/// So the first step, `list`, asks once for those rooms (`GET /mutual_rooms`, a few pages), from a server that says it
/// serves them (`MutualRoomsRoute`: v1.19, or MSC2666's stable-path flag, which Synapse lists; features follow the server);
/// the refetches go to the candidates it names. What the server says is read from the versions the account's store
/// recorded (`SupportedVersionsReading`: the owner's facts refresh, at ownership, after a wake once an hour of awake time
/// old, and every 6 hours of awake time in the app), and `/versions` is asked only while the store knows nothing. A server
/// that says nothing of the list, or refuses it (`M_UNRECOGNIZED`, a 404), is asked room by room instead: `check` reads the person's member event
/// (`GET /rooms/{roomId}/state/m.room.member/{userId}`) of at most `batch` candidates per step, never more than
/// `concurrentChecks` at once, and a refetch goes to every room where the server holds one, of any membership (a 404 or
/// 403 is "never a member"). Each step's progress is the payload, so a quit resumes at the next unchecked room. A rate
/// limit waits the server's delay at the coordinator's admission and the step is retried under `mustSucceed`.
///
/// ```swift
/// try kinds.register(UnignoreMembershipKind(sender: sender, account: key, kinds: registry, time: time, versions: stored))
/// _ = try UnignoreMembershipKind.enqueue(bob, candidates: rooms, creator: creator, trace: trace, in: &txn)
/// ```
package struct UnignoreMembershipKind: IntentKind {
    /// `sync.unignoreMembership`.
    package static var id: IntentKindID { IntentKindID("sync.unignoreMembership") }
    /// The refetches it decides must happen eventually.
    package static var profile: RetryProfile { .mustSucceed }
    /// The first step.
    package static var initialStep: UnignoreMembershipStep { .list }
    /// Nothing waits for the user.
    package static var userParking: UserParking { .never }
    /// Independent of every lane.
    package static var permittedLanes: Set<LaneKind> { [.independent] }
    /// One payload encoding so far.
    package static var payloadVersions: DeclaredPayloadVersions { .firstOnly }

    /// The rooms one `check` step asks about.
    package static let batch = 8
    /// The member reads one `check` step has in flight at most.
    package static let concurrentChecks = 4
    /// The most `/mutual_rooms` pages one `list` reads (1,000 rooms a page on tuwunel); a longer list is checked room by room.
    static let pageLimit = 10

    /// The coordinator.
    private let sender: any RequestSender
    /// The account the requests are sent for.
    private let scope: RequestScope
    /// The registry the refetches are created through.
    private let kinds: IntentKindRegistry
    /// The process's clocks, whose activity tracks the member reads.
    private let time: TimeSource
    /// The versions the account's store recorded.
    private let versions: any SupportedVersionsReading

    /// A membership kind for `account`, creating refetches through `kinds`, its reads tracked by `time`'s activity, the
    /// server's offer read from `versions`.
    package init(
        sender: any RequestSender, account: AccountKey, kinds: IntentKindRegistry, time: TimeSource, versions: any SupportedVersionsReading
    ) {
        self.sender = sender
        scope = .account(account)
        self.kinds = kinds
        self.time = time
        self.versions = versions
    }

    /// Queues the question for `user` about `candidates`.
    package static func enqueue(
        _ user: UserId, candidates: [RefetchCandidate], creator: IntentCreator, trace: TraceID, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> IntentID {
        let id = IntentID.random()
        let new = NewIntent<UnignoreMembershipKind>(
            id: id, payload: UnignoreMembershipPayload(intent: id, user: user, candidates: candidates),
            key: IdempotencyKey(kind: Self.id, naturalText: "unignore-members:\(user.rawValue):\(id.description)"), source: .internalWork,
            dependencies: [], trace: trace)
        switch try creator.insert(new, in: &txn) {
        case .inserted(let intent), .alreadyPresent(let intent), .alreadyLive(let intent): return intent
        }
    }

    /// Both steps are reads.
    package func placement(of step: UnignoreMembershipStep) -> StepPlacement {
        .remote(.idempotent, .response)
    }

    /// Independent.
    package func lane(for payload: UnignoreMembershipPayload) -> Lane {
        .independent
    }

    /// No local steps.
    package func runLocal(_ step: UnignoreMembershipStep, _ payload: UnignoreMembershipPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<UnignoreMembershipStep, UnignoreMembershipPayload>
    {
        .failed(.localFault)
    }

    /// `list`: the shared rooms, or that the server does not serve them; `check`: the next batch, room by room.
    package func runRemote(_ step: UnignoreMembershipStep, _ payload: UnignoreMembershipPayload, trace: TraceID) async throws(RemoteFailure)
        -> UnignoreMembershipAnswer
    {
        switch step {
        case .list: try await sharedRooms(with: payload.user, trace: trace)
        case .check: try await check(Array(payload.candidates.prefix(Self.batch)), user: payload.user, trace: trace)
        }
    }

    /// Queues the refetches the answer decides, and moves on.
    package func record(
        _ step: UnignoreMembershipStep, _ response: UnignoreMembershipAnswer, _ payload: UnignoreMembershipPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<UnignoreMembershipStep, UnignoreMembershipPayload> {
        let creator = IntentCreator(kinds: kinds)
        let trace = TraceID.random()
        switch response {
        case .notServed:
            return payload.candidates.isEmpty ? .succeeded : .next(.check, payload)
        case .shared(let rooms):
            try Self.refetch(payload.candidates.filter { rooms.contains($0.room) }, creator: creator, trace: trace, in: &txn)
            return .succeeded
        case .checked(let members, let count):
            try Self.refetch(payload.candidates.prefix(count).filter { members.contains($0.room) }, creator: creator, trace: trace, in: &txn)
            let rest = payload.dropping(count)
            return rest.candidates.isEmpty ? .succeeded : .next(.check, rest)
        }
    }

    /// Never asked: refusals are answers of the reads.
    package func interpret(_ rejection: ErrorCode, at step: UnignoreMembershipStep) -> RejectionMeaning {
        .failure
    }

    /// Never asked: the reads are confirmed by their responses.
    package func verify(_ step: UnignoreMembershipStep, _ payload: UnignoreMembershipPayload, trace: TraceID) async
        -> VerificationOutcome<UnignoreMembershipAnswer>
    {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: UnignoreMembershipStep, _ payload: UnignoreMembershipPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// A read is simply sent again.
    package func resumption(of step: UnignoreMembershipStep) -> Resumption<UnignoreMembershipStep> {
        .resendCommittedBytes
    }

    /// Queues the refetch of each candidate.
    private static func refetch(_ candidates: [RefetchCandidate], creator: IntentCreator, trace: TraceID, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        for candidate in candidates {
            _ = try UnignoreRefetchKind.enqueue(candidate.room, stop: candidate.stop, creator: creator, trace: trace, in: &txn)
        }
    }

    /// The rooms the account shares with `user` now, from a server that says it serves `/mutual_rooms` and does.
    private func sharedRooms(with user: UserId, trace: TraceID) async throws(RemoteFailure) -> UnignoreMembershipAnswer {
        let options = ReadOptions(base: SendOptions(priority: .prefetch, trace: trace))
        do {
            let offered: SupportedVersions
            if case .known(let recorded) = await versions.supportedVersions() {
                offered = recorded
            } else {
                offered = try await sender.read(GetVersions(), scope: scope, options: options).value
            }
            guard case .served = MutualRoomsRoute(offered) else {
                return .notServed
            }
            var rooms: Set<RoomId> = []
            var from: String?
            for _ in 0..<Self.pageLimit {
                let page = try await sender.read(GetMutualRooms(userId: user, from: from), scope: scope, options: options).value
                rooms.formUnion(page.joined)
                guard let next = page.nextBatch else {
                    return .shared(rooms)
                }
                from = next
            }
            return .notServed
        } catch .rejected(_, status: 404), .rejected(.unrecognized, status: _) {
            return .notServed
        } catch {
            throw RemoteFailure(error)
        }
    }

    /// Reads `user`'s member event in each of `batch`, at most `concurrentChecks` at once.
    private func check(_ batch: [RefetchCandidate], user: UserId, trace: TraceID) async throws(RemoteFailure) -> UnignoreMembershipAnswer {
        let type: EventType
        do {
            type = try EventType("m.room.member")
        } catch {
            throw .classified(.localFault)
        }
        let sender = self.sender
        let scope = self.scope
        let rooms = batch.map(\.room)
        let outcomes = await withTrackedTaskGroup(in: time.activity, of: (RoomId, Result<Bool, RemoteFailure>).self) { group in
            var results: [(RoomId, Result<Bool, RemoteFailure>)] = []
            var next = 0
            func add() {
                guard next < rooms.count else {
                    return
                }
                let room = rooms[next]
                next += 1
                group.addTask("sync.unignoreMembership.read") {
                    (room, await Self.isMember(user, of: room, type: type, sender: sender, scope: scope, trace: trace))
                }
            }
            for _ in 0..<Self.concurrentChecks {
                add()
            }
            while let result = await group.next() {
                results.append(result)
                add()
            }
            return results
        }
        var members: Set<RoomId> = []
        for (room, outcome) in outcomes {
            switch outcome {
            case .success(true): members.insert(room)
            case .success(false): break
            case .failure(let failure): throw failure
            }
        }
        return .checked(members: members, count: batch.count)
    }

    /// Whether the server holds a member event of `user` in `room`: 404 and 403 are "never a member".
    private static func isMember(
        _ user: UserId, of room: RoomId, type: EventType, sender: any RequestSender, scope: RequestScope, trace: TraceID
    ) async -> Result<Bool, RemoteFailure> {
        do {
            _ = try await sender.read(
                GetRoomStateWithKey(roomId: room, eventType: type, stateKey: StateKey(user.rawValue), format: nil), scope: scope,
                options: ReadOptions(base: SendOptions(priority: .prefetch, trace: trace)))
            return .success(true)
        } catch .rejected(_, status: 404) {
            return .success(false)
        } catch .rejected(_, status: 403) {
            return .success(false)
        } catch {
            return .failure(RemoteFailure(error))
        }
    }
}

/// A room a refetch may go to, with the event it pages back to.
package struct RefetchCandidate: Sendable, Hashable, JSONCodable {
    /// The room.
    package let room: RoomId
    /// The refetch's stop (`UnignoreRefetchPayload.stop`).
    package let stop: EventId

    /// A candidate from its parts.
    package init(room: RoomId, stop: EventId) {
        self.room = room
        self.stop = stop
    }

    /// Decodes `[room, stop]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let parts = try json.elements()
        guard parts.count == 2 else {
            throw TaggedJSON.violation("refetchCandidate")
        }
        self.init(room: try RoomId(json: parts[0]), stop: try EventId(json: parts[1]))
    }

    /// Encodes `[room, stop]`.
    package func jsonValue() -> JSONValue {
        [room.jsonValue(), stop.jsonValue()]
    }
}

/// The persisted state of one `sync.unignoreMembership` intent: the person and the candidates not yet decided.
package struct UnignoreMembershipPayload: IntentPayload {
    /// The intent's own ID.
    package let intent: IntentID
    /// The person no longer ignored.
    package let user: UserId
    /// The rooms still to decide, in order.
    package let candidates: [RefetchCandidate]

    /// A payload from its parts.
    package init(intent: IntentID, user: UserId, candidates: [RefetchCandidate]) {
        self.intent = intent
        self.user = user
        self.candidates = candidates
    }

    /// Decodes `{intent, user, candidates}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        self.init(
            intent: try IntentIDText.decode(json.member("intent")), user: try json.decode(UserId.self, at: "user"),
            candidates: try json.decode([RefetchCandidate].self, at: "candidates"))
    }

    /// Encodes `{intent, user, candidates}`.
    package func jsonValue() -> JSONValue {
        ["intent": .string(intent.description), "user": user.jsonValue(), "candidates": .array(candidates.map { $0.jsonValue() })]
    }

    /// The same question without its first `count` candidates.
    func dropping(_ count: Int) -> UnignoreMembershipPayload {
        UnignoreMembershipPayload(intent: intent, user: user, candidates: Array(candidates.dropFirst(count)))
    }
}

/// The steps of `sync.unignoreMembership`.
package enum UnignoreMembershipStep: String, IntentStep {
    /// The shared rooms, in one list.
    case list
    /// The next batch of candidates, room by room.
    case check
}

/// What one step learned.
package enum UnignoreMembershipAnswer: Sendable, Equatable {
    /// The server does not list shared rooms: ask room by room.
    case notServed
    /// The rooms the account shares with the person now.
    case shared(Set<RoomId>)
    /// Of the first `count` candidates, the rooms where the server holds a member event of the person.
    case checked(members: Set<RoomId>, count: Int)
}
