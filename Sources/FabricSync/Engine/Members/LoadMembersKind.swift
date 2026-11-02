package import FabricAPI
package import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricStore
package import FabricWork

/// `sync.loadMembers` (DC 9.3 "fetch on open", spec "Lazy-loading room members"): makes a lazily loaded room's member
/// list complete when the user opens its member list or starts a mention completion in it, whatever the room's size.
///
/// `plan` reads the room's member coverage and ends at once for a complete list (or a room the store never applied);
/// otherwise it records the stored position token as `at`, the pending commit and the room's epochs
/// (`MemberFetchPlan`, as `sync.resolveSenders` does). While a stream delta of the room is being applied in state parts
/// it plans nothing, since the answer at the position before the delta would be older than what the earlier parts
/// wrote: `awaitParts` waits for the commit that ends the parts (`StatePartsWait`, as a send's `awaitPrerequisites`
/// does) and plans then, so the list a user opened during the parts still completes after them (the model asks only
/// once). `fetchMembers` sends `GET /rooms/{roomId}/members?at=<token>` with no size ceiling and spills the answer
/// to the intent's spill file. `applyMembers` then writes the member
/// events in bounded parts, each its own transaction of at most `SnapshotChunkLimits.standard` (2,000 events or 2 MiB
/// of their bytes, read 25 at a time: the state parts of backbone 2.1 and the snapshot chunks of DC 6.9, counted, never
/// timed), with the stream-wins rule (a key the stream wrote after
/// the plan keeps the stream's value). Every part first checks the room's `room_epoch` and `live_gap_seq` against the
/// plan, and that its member coverage was last written before the plan (`MemberCapture.admits`): a reset, a
/// non-contiguous batch, another read that completed the list or a delta that showed it stale in between plans again. Only the last part marks the list complete and
/// settles the room's pending sender lookups, so no reader takes a half-written list as complete; `discardSpill`
/// deletes the file after it committed. A spill file that is gone (an ownership change empties `staging/spill/`)
/// plans again, and a plan that finds the list complete in the meantime deletes a file an earlier read left.
///
/// Lane `.independent`, profile `userVisible`, never parks, any owner; idempotency key `members:<room>`, so a request
/// while one is live for the room reuses it, and a request after it ended (a later membership epoch made the list
/// partial again) starts a new one.
///
/// ```swift
/// let parts = StatePartsWait(readers: readers, feed: feed, time: time)
/// try kinds.register(LoadMembersKind(sender: coordinator, account: key, paths: store.paths, parts: parts))
/// _ = try LoadMembersKind.enqueue(room, source: .internalWork, trace: trace, creator: creator, in: &txn)
/// ```
package struct LoadMembersKind: IntentKind {
    /// `sync.loadMembers`.
    package static var id: IntentKindID { IntentKindID("sync.loadMembers") }
    /// The user is looking at the partial list.
    package static var profile: RetryProfile { .userVisible }
    /// The first step.
    package static var initialStep: LoadMembersStep { .plan }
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
    /// The account's files, for the spill file.
    private let paths: AccountPaths
    /// The bounds of one part: the snapshot chunks of DC 6.9, so a member list and a state snapshot are written in the
    /// same bounded transactions.
    private let limits: SnapshotChunkLimits
    /// The wait of `awaitParts`.
    private let parts: StatePartsWait

    /// A kind reading through `sender` for `account`, spilling under `paths`, waiting through `parts`, in parts of the
    /// standard bounds.
    package init(sender: any RequestSender, account: AccountKey, paths: AccountPaths, parts: StatePartsWait) {
        self.init(sender: sender, account: account, paths: paths, parts: parts, limits: .standard)
    }

    /// A kind with explicit part bounds (tests exercise several parts with few members).
    package init(sender: any RequestSender, account: AccountKey, paths: AccountPaths, parts: StatePartsWait, limits: SnapshotChunkLimits) {
        self.sender = sender
        scope = .account(account)
        self.paths = paths
        self.parts = parts
        self.limits = limits
    }

    /// Queues the loading of `room`'s whole member list unless one is live for it; returns the live or new intent.
    @discardableResult
    package static func enqueue(_ room: RoomId, source: IntentSource, trace: TraceID, creator: IntentCreator, in txn: inout WriteTransaction)
        throws(StoreFailure) -> IntentID
    {
        let id = IntentID.random()
        let new = NewIntent<LoadMembersKind>(
            id: id, payload: LoadMembersPayload(intent: id, room: room, progress: .planning), key: key(of: room), source: source,
            dependencies: [], trace: trace)
        switch try creator.insert(new, in: &txn) {
        case .inserted(let intent), .alreadyPresent(let intent), .alreadyLive(let intent): return intent
        }
    }

    /// The idempotency key of `room`'s loading.
    package static func key(of room: RoomId) -> IdempotencyKey {
        IdempotencyKey(kind: id, naturalText: "members:\(room.rawValue)")
    }

    /// The read is remote; planning and the parts are local. `awaitParts` is a wait that resolves without the user, so
    /// the engine runs its readiness wait first (`awaitReadiness`), and the read it plans goes out at once.
    package func placement(of step: LoadMembersStep) -> StepPlacement {
        switch step {
        case .fetchMembers: .remote(.idempotent, .response)
        case .awaitParts: .local(.freezesRequest)
        case .plan, .applyMembers, .discardSpill: .local(.ordinary)
        }
    }

    /// Independent.
    package func lane(for payload: LoadMembersPayload) -> Lane {
        .independent
    }

    /// `plan` and `awaitParts`, one part of `applyMembers`, and `discardSpill`.
    package func runLocal(_ step: LoadMembersStep, _ payload: LoadMembersPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<LoadMembersStep, LoadMembersPayload>
    {
        switch (step, payload.progress) {
        case (.plan, _), (.awaitParts, _):
            return try plan(payload, in: &txn)
        case (.applyMembers, .applying(let plan, let offset)):
            return try applyPart(plan, from: offset, payload, in: &txn)
        case (.discardSpill, _):
            StateSnapshotSpill(paths: paths, intent: payload.intent).delete()
            return .succeeded
        case (.fetchMembers, _), (.applyMembers, _):
            return .failed(.localFault)
        }
    }

    /// `GET /rooms/{roomId}/members?at=` into the spill file; a definitive refusal is returned, not thrown.
    package func runRemote(_ step: LoadMembersStep, _ payload: LoadMembersPayload, trace: TraceID) async throws(RemoteFailure)
        -> MemberLoadResponse
    {
        guard case .fetchMembers = step, case .fetching(let plan) = payload.progress else {
            throw .classified(.localFault)
        }
        let received: Received<GetMembersByRoomResponse>
        do {
            received = try await sender.read(
                GetMembersByRoom(roomId: payload.room, at: plan.at?.rawValue), scope: scope,
                options: ReadOptions(base: SendOptions(priority: .visible, trace: trace)))
        } catch .rejected(let kind, _) {
            guard let code = kind.errorCode ?? MatrixErrorKind.unknown.errorCode else {
                throw .classified(.permanent)
            }
            return .rejected(code)
        } catch {
            throw RemoteFailure(error)
        }
        do {
            _ = try StateSnapshotSpill(paths: paths, intent: payload.intent).write((received.value.chunk ?? []).map(\.event.raw.bytes))
        } catch {
            throw .classified(error.failureClass)
        }
        return .spilled
    }

    /// A spilled answer goes on to its first part; a refused read ends the loading (the user cannot read the room's
    /// members, and the list stays labelled partial).
    package func record(
        _ step: LoadMembersStep, _ response: MemberLoadResponse, _ payload: LoadMembersPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<LoadMembersStep, LoadMembersPayload> {
        switch (step, response, payload.progress) {
        case (.fetchMembers, .spilled, .fetching(let plan)):
            return .next(.applyMembers, payload.at(.applying(plan, offset: 0)))
        case (.fetchMembers, .rejected(let code), .fetching):
            return .failed(.rejected(code))
        case (.fetchMembers, _, _), (.plan, _, _), (.awaitParts, _, _), (.applyMembers, _, _), (.discardSpill, _, _):
            return .failed(.localFault)
        }
    }

    /// Never asked: the read returns definitive rejections as responses.
    package func interpret(_ rejection: ErrorCode, at step: LoadMembersStep) -> RejectionMeaning {
        .failure
    }

    /// Never asked: the read is confirmed by its response.
    package func verify(_ step: LoadMembersStep, _ payload: LoadMembersPayload, trace: TraceID) async -> VerificationOutcome<MemberLoadResponse> {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: LoadMembersStep, _ payload: LoadMembersPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// The read is simply read again.
    package func resumption(of step: LoadMembersStep) -> Resumption<LoadMembersStep> {
        .resendCommittedBytes
    }

    /// `awaitParts` waits until a commit ends the state parts of the room's stream delta, or the bound.
    package func awaitReadiness(for step: LoadMembersStep, _ payload: LoadMembersPayload) async {
        guard case .awaitParts = step else {
            return
        }
        await parts.awaitEnd(of: payload.room)
    }

    /// Ends for a complete list (deleting a file an earlier read left), waits while a stream delta of the room is being
    /// applied in state parts, and otherwise plans the read.
    private func plan(_ payload: LoadMembersPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<LoadMembersStep, LoadMembersPayload>
    {
        guard case .interned(let nid) = try txn.lookup(payload.room), try Self.isPartial(nid, in: txn) else {
            StateSnapshotSpill(paths: paths, intent: payload.intent).delete()
            return .succeeded
        }
        if try PartsCoverageStore.holds(nid: nid, in: txn) {
            return .next(.awaitParts, payload.at(.planning))
        }
        guard let plan = try MemberFetchPlan.planned(nid, in: txn) else {
            StateSnapshotSpill(paths: paths, intent: payload.intent).delete()
            return .succeeded
        }
        return .next(.fetchMembers, payload.at(.fetching(plan)))
    }

    /// Writes the part of the spilled answer that starts at byte `offset`: plans again when the room moved on or the file
    /// is gone, completes the list with the last part, and otherwise continues at the next part.
    private func applyPart(_ plan: MemberFetchPlan, from offset: UInt64, _ payload: LoadMembersPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<LoadMembersStep, LoadMembersPayload>
    {
        let nid = try txn.intern(payload.room)
        guard try MemberCapture.admits(plan.capture, issuedAt: plan.issuedAt, room: nid, in: txn) else {
            return .next(.plan, payload.at(.planning))
        }
        let reader: SpillReader
        do {
            switch try StateSnapshotSpill(paths: paths, intent: payload.intent).open(from: SpillCursor(offset: offset), limits: limits) {
            case .missing: return .next(.plan, payload.at(.planning))
            case .opened(let opened): reader = opened
            }
        } catch {
            return try Self.unreadable(error, payload)
        }
        while true {
            let batch: [SpillRecord]
            do {
                batch = try reader.nextBatch()
            } catch {
                return try Self.unreadable(error, payload)
            }
            guard !batch.isEmpty else {
                break
            }
            try MemberListApply.write(Self.events(batch, room: payload.room), room: payload.room, nid: nid, issuedAt: plan.issuedAt, in: &txn)
        }
        switch reader.position {
        case .more:
            return .next(.applyMembers, payload.at(.applying(plan, offset: reader.cursor.offset)))
        case .last:
            try MemberListApply.complete(room: payload.room, nid: nid, in: &txn)
            try SenderLookups.settleAll(room: nid, in: &txn)
            return .next(.discardSpill, payload.at(.finished))
        }
    }

    /// What an unreadable spill file means: a malformed one plans again (the answer is fetched again), and a full disk or
    /// another file-system fault fails the transaction for the engine's retry.
    private static func unreadable(_ failure: SpillFailure, _ payload: LoadMembersPayload) throws(StoreFailure)
        -> StepResult<LoadMembersStep, LoadMembersPayload>
    {
        switch failure {
        case .malformed: return .next(.plan, payload.at(.planning))
        case .diskFull: throw .diskFull
        case .io(let code): throw .io(code: Int32(truncatingIfNeeded: code))
        }
    }

    /// The events of spill records; a record that does not parse is left out (it has no key to write).
    private static func events(_ records: [SpillRecord], room: RoomId) -> [Decoded<TimelineEvent>] {
        records.compactMap { record in
            (try? JSONDocument.parse(record.bytes)).map { TimelineEvent.decode($0.root, room: .container(room)) }
        }
    }

    /// Whether `room`'s member list is partial (a room without metadata has nothing to complete).
    static func isPartial(_ room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .known(let meta) = try RoomMetaStore.presence(of: room, in: txn), case .partial = meta.memberCoverage else {
            return false
        }
        return true
    }
}

/// The steps of `sync.loadMembers`.
package enum LoadMembersStep: String, IntentStep {
    /// Reads the coverage and plans the read, or ends.
    case plan
    /// Waits for the end of the state parts of the room's stream delta, then plans as `plan` does.
    case awaitParts
    /// `GET /rooms/{roomId}/members?at=` into the spill file.
    case fetchMembers
    /// One bounded part of the answer, repeated.
    case applyMembers
    /// Deletes the spill file after the last part committed.
    case discardSpill
}

/// What `fetchMembers` got.
package enum MemberLoadResponse: Sendable, Equatable {
    /// The answer is in the spill file.
    case spilled
    /// The server refused the read definitively.
    case rejected(ErrorCode)
}
