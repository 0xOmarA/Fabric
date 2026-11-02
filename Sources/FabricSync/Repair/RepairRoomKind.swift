package import FabricCore
package import FabricStore
package import FabricWork

/// `sync.repairRoom` (DC 6.9): replaces a room's derived server state from an authoritative snapshot and
/// recomputes its projections. It never touches the timeline: quarantined events come back through the
/// quarantine gap's fill in server order, so no page fetched before interleaved sync commits is ever spliced
/// at the live end (attack R3-INTEGRITY-02), and there is no `fetchLatest` step.
///
/// | Step | Placement | Action |
/// |------|-----------|--------|
/// | `capture` | local | Bumps and records the room's `room_epoch`, marks the room `repairing`. |
/// | `fetchState` | remote, idempotent read | `GET /state` into `staging/spill/intent-<id>.json` at a recorded commit. |
/// | `applyState` | local, repeated | One chunk of at most 2,000 keys or 2 MiB with the stream-wins rule; a stale epoch restarts at `capture`, a missing spill file refetches (`snapshotMissing`); the last chunk finishes the snapshot. |
/// | `replay` | local | Deletes the spill file, then replays the room's `quarantine_item` rows through their normal paths. |
/// | `rebuild` | local, repeated | One chunk of one projection's rebuild of the room per transaction, at most 2,000 keys (`RoomRebuildBudget`), with the epoch check (`ChunkedRoomRebuild`; any other projection rebuilds the room in one transaction); then deletes `room_health`. |
/// | `verify` | local | Re-runs the detectors: none fires, the room's quarantine rows go; one fires, the room is degraded again and, unless automatic repair stopped, the intent's first pass is followed by a second from `capture`. |
///
/// Lane `.independent`, so a stuck send never blocks repair; the idempotency key `repair:<room>` is held only
/// by a live repair, so a repair that ends `failed` (its snapshot refused) stays visible in the room's health
/// and never blocks the next one (backbone 4.2). Every step resumes safely after a crash, kill or handover:
/// the read is idempotent, the chunks are upserts guarded by the epoch check, and the only scratch file is
/// refetched when missing (R3-INTEGRITY-06).
///
/// ```swift
/// try kinds.register(RepairRoomKind(steps: steps, account: me, projections: projections))
/// ```
package struct RepairRoomKind: IntentKind {
    /// `sync.repairRoom`.
    package static var id: IntentKindID { IntentKindID("sync.repairRoom") }
    /// A repair the user can see; it never gives up on transient failures.
    package static var profile: RetryProfile { .userVisible }
    /// The first step.
    package static var initialStep: RepairStep { .capture }
    /// Nothing waits for the user.
    package static var userParking: UserParking { .never }
    /// Independent of every lane.
    package static var permittedLanes: Set<LaneKind> { [.independent] }
    /// One payload encoding so far.
    package static var payloadVersions: DeclaredPayloadVersions { .firstOnly }

    /// The snapshot steps.
    private let steps: StateSnapshotSteps
    /// The account, whose own receipts the replay restores.
    private let account: UserId
    /// The store's projections in run order (the list the registry was built from).
    private let projections: [any Projection]
    /// The work of one `rebuild` chunk (`standard` in production).
    private let rebuildBudget: RoomRebuildBudget

    /// A repair kind over `steps`, rebuilding `projections` in chunks of `rebuildBudget` keys (production keeps
    /// `standard`; a test lowers it to see several chunks in a small room).
    package init(steps: StateSnapshotSteps, account: UserId, projections: [any Projection], rebuildBudget: RoomRebuildBudget = .standard) {
        self.steps = steps
        self.account = account
        self.projections = projections
        self.rebuildBudget = rebuildBudget
    }

    /// The idempotency key of a room's repair.
    package static func key(for room: RoomId) -> IdempotencyKey {
        IdempotencyKey(kind: id, naturalText: "repair:\(room.rawValue)")
    }

    /// The read is remote; everything else is local.
    package func placement(of step: RepairStep) -> StepPlacement {
        switch step {
        case .fetchState: .remote(.idempotent, .response)
        case .capture, .applyState, .replay, .rebuild, .verify: .local(.ordinary)
        }
    }

    /// Independent.
    package func lane(for payload: RepairRoomPayload) -> Lane {
        .independent
    }

    /// The local steps.
    package func runLocal(_ step: RepairStep, _ payload: RepairRoomPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<RepairStep, RepairRoomPayload>
    {
        switch (step, payload.progress) {
        case (.capture, _):
            return try capture(payload, in: &txn)
        case (.applyState, .applying(let capture, let application)):
            switch try steps.applyChunk(payload.room, intent: payload.intent, capture: capture.snapshot, application: application, in: &txn) {
            case .stale: return .next(.capture, payload.at(.capturing))
            case .missing: return .next(.fetchState, payload.at(.fetching(capture)))
            case .applied(let next):
                try Self.reachAfterStateChunk()
                return .next(.applyState, payload.at(.applying(capture, next)))
            case .finished:
                try Self.reachAfterStateChunk()
                return .next(.replay, payload.at(.replaying(capture)))
            }
        case (.replay, .replaying(let capture)):
            steps.discardSpill(of: payload.intent)
            guard try StateSnapshotSteps.isCurrent(payload.room, capture: capture.snapshot, in: txn) else {
                return .next(.capture, payload.at(.capturing))
            }
            try QuarantineResidue.replay(try txn.quarantineItems(of: .room(payload.room)), room: payload.room, account: account, in: &txn)
            return .next(.rebuild, payload.at(.rebuilding(capture, .first)))
        case (.rebuild, .rebuilding(let capture, let progress)):
            guard try StateSnapshotSteps.isCurrent(payload.room, capture: capture.snapshot, in: txn) else {
                return .next(.capture, payload.at(.capturing))
            }
            guard let projection = projections.dropFirst(progress.projection).first else {
                try RoomHealthStore.clear(payload.room, in: &txn)
                return .next(.verify, payload.at(.verifying(capture)))
            }
            let next = try RoomRebuildRun.chunk(of: projection, room: payload.room, from: progress, within: rebuildBudget, in: &txn)
            return .next(.rebuild, payload.at(.rebuilding(capture, next)))
        case (.verify, .verifying(let capture)):
            return try verify(payload, capture: capture, in: &txn)
        case (.fetchState, _), (.applyState, _), (.replay, _), (.rebuild, _), (.verify, _):
            return .failed(.localFault)
        }
    }

    /// `fetchState`.
    package func runRemote(_ step: RepairStep, _ payload: RepairRoomPayload, trace: TraceID) async throws(RemoteFailure) -> RepairResponse {
        guard case .fetchState = step else {
            throw .classified(.localFault)
        }
        switch try await steps.fetch(payload.room, intent: payload.intent, trace: trace) {
        case .spilled(let application): return .snapshot(application)
        case .rejected(let code): return .rejected(code)
        }
    }

    /// A spilled snapshot goes on to `applyState`; a refused one ends the repair `failed` with the room
    /// degraded again, so the next repair is not blocked and the room shows why.
    package func record(_ step: RepairStep, _ response: RepairResponse, _ payload: RepairRoomPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<RepairStep, RepairRoomPayload>
    {
        switch (step, response, payload.progress) {
        case (.fetchState, .snapshot(let application), .fetching(let capture)):
            return .next(.applyState, payload.at(.applying(capture, application)))
        case (.fetchState, .rejected(let code), .fetching(let capture)):
            try RoomHealthStore.markDegraded(
                payload.room, reason: payload.reason, repairs: capture.repairs(endingWith: payload.reason), in: &txn)
            return .failed(.rejected(code))
        case (.fetchState, _, _), (.capture, _, _), (.applyState, _, _), (.replay, _, _), (.rebuild, _, _), (.verify, _, _):
            return .failed(.localFault)
        }
    }

    /// Never asked: `fetchState` returns definitive rejections as responses.
    package func interpret(_ rejection: ErrorCode, at step: RepairStep) -> RejectionMeaning {
        .failure
    }

    /// Never asked: the read is confirmed by its response.
    package func verify(_ step: RepairStep, _ payload: RepairRoomPayload, trace: TraceID) async -> VerificationOutcome<RepairResponse> {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: RepairStep, _ payload: RepairRoomPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// The read is simply read again.
    package func resumption(of step: RepairStep) -> Resumption<RepairStep> {
        .resendCommittedBytes
    }

    /// The debug crash point after an `applyState` chunk's writes, inside its transaction (`SyncCrashPoints`): an armed
    /// `fail` throws, so the chunk rolls back as a kill before its commit leaves it.
    private static func reachAfterStateChunk() throws(StoreFailure) {
        if case .fail = SyncCrashPoints.afterStateChunk.reach() {
            throw SyncCrashPoints.injected(SyncCrashPoints.afterStateChunk)
        }
    }

    /// `capture`: bumps and records the epoch and marks the room `repairing`; a room the store has never
    /// applied has nothing to repair.
    private func capture(_ payload: RepairRoomPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<RepairStep, RepairRoomPayload>
    {
        let prior: UnsuccessfulRepairs? =
            switch try RoomHealthStore.health(of: payload.room, in: txn) {
            case .healthy: nil
            case .degraded(let record), .repairing(let record): UnsuccessfulRepairs(anomaly: record.reason, count: record.repairs)
            }
        guard let snapshot = try StateSnapshotSteps.capture(payload.room, in: &txn) else {
            try RoomHealthStore.clear(payload.room, in: &txn)
            return .succeeded
        }
        try RoomHealthStore.markRepairing(payload.room, reason: payload.reason, in: &txn)
        return .next(.fetchState, payload.at(.fetching(RepairCapture(snapshot: snapshot, prior: prior))))
    }

    /// `verify`: with no anomaly the quarantine rows of deltas the capture covered are deleted (their values
    /// were replayed). A room quarantined again during the repair keeps them, and any anomaly degrades the room
    /// with this repair counted: one more consecutive unsuccessful repair when the room's recorded anomaly is
    /// the same, a count of one when it changed (DC 6.9 counts repairs that ended with the same anomaly).
    /// While that count is below `RoomAnomalies.repairsBeforeStopping`, the intent's first pass is followed by a
    /// second from `capture`: a quarantine reported while this repair ran queued nothing (this intent holds
    /// `repair:<room>`), and no later batch reports it again, so only this continuation replays the new
    /// `quarantine_item` rows. The second pass ends the intent whatever it finds (the room stays degraded, and
    /// the anomaly's next report queues a new repair while its count allows), so passes that keep finding
    /// different anomalies never loop, and a second consecutive repair with the same anomaly stops automatic
    /// repair for it (no repair loop).
    private func verify(_ payload: RepairRoomPayload, capture: RepairCapture, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<RepairStep, RepairRoomPayload>
    {
        let quarantinedAgain: Bool =
            switch try txn.quarantine(of: .room(payload.room)) {
            case .clear: false
            case .quarantined(let record): record.lastCommit > capture.snapshot.commit
            }
        let anomaly = try AnomalyDetectors.storedStateAnomaly(of: payload.room, in: txn) ?? (quarantinedAgain ? .quarantined : nil)
        guard let anomaly else {
            try txn.clearQuarantine(.room(payload.room))
            return .succeeded
        }
        let repairs = capture.repairs(endingWith: anomaly)
        try RoomHealthStore.markDegraded(payload.room, reason: anomaly, repairs: repairs, in: &txn)
        switch payload.pass {
        case .first where repairs < RoomAnomalies.repairsBeforeStopping:
            return .next(.capture, payload.repeated())
        case .first, .again:
            return .succeeded
        }
    }
}
