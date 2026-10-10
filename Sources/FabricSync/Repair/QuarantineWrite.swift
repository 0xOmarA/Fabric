package import FabricCore
package import FabricProtocol
package import FabricStore

/// The quarantine write of DC 6.9 and backbone 2.7: what the batch applier does, in the outer transaction,
/// after a room's savepoint rolled back with an isolatable failure.
///
/// A room the store has never seen first gets the own membership its `join` or `leave` section states, as a
/// section-only delta would set it, so the room is neither shown nor sent to as `left` (C20). Then the room's delta
/// is split into what the server sends again and what it never does:
///
/// 1. Residue: the delta's own receipts, room account data and invite or knock stripped state are applied at
///    once through their normal paths, in a savepoint of their own (`QuarantineResidue`); only if that throws
///    too is the latest value per key kept in `quarantine_item`.
/// 2. Seal and gap: the timeline is treated as not delivered at all. The live end is sealed, `live_gap_seq`
///    moves on, and a gap with cause `quarantined` goes at main's live end with `backward_token` = the
///    response's `next_batch` (a valid `from` for `dir=b`, DC D19) and `forward_token` = the request's `since`
///    when the live end was continuous in the request's epoch. Never the batch's `prev_batch`: it points
///    before the timeline that was not placed, and a fill from it would skip the quarantined events. Beside a
///    gap already at the live end, that gap keeps its ID and takes the new backward token (DC 7.3), so
///    consecutive quarantined deltas make one gap spanning all of them.
/// 3. The room's `quarantine` row counts the delta (first failure and raw bytes kept from the first one).
/// 4. The room becomes `degraded(quarantined)` and `sync.repairRoom` is queued (`RoomAnomalies`).
///
/// The next batch for the room cannot be `streamContinuous` (the live end is sealed), so it is appended after
/// the gap and never shown as contiguous with the events before it; the quarantined events are placed by the
/// gap's normal fill at their true position in server order, with the residue's receipts already stored.
///
/// ```swift
/// do {
///     try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in try ingest(delta, &txn) }
/// } catch where error.scope == .isolatable {
///     try quarantine.write(QuarantinedDelta(delta: delta, failure: error, raw: raw, stream: edges, batch: kind), trace: trace, in: &txn)
/// }
/// ```
package struct QuarantineWrite: Sendable {
    /// The account whose own receipts the residue keeps.
    private let account: UserId
    /// Records the anomaly and queues the repair.
    private let anomalies: RoomAnomalies

    /// A quarantine write for `account`'s store.
    package init(account: UserId, anomalies: RoomAnomalies) {
        self.account = account
        self.anomalies = anomalies
    }

    /// Quarantines one room delta whose savepoint rolled back.
    package func write(_ quarantined: QuarantinedDelta, trace: TraceID, in txn: inout WriteTransaction) throws(StoreFailure) -> QuarantineOutcome {
        let room = quarantined.delta.room
        try recordFirstMembership(stated: quarantined.delta.section.group, room: room, in: &txn)
        let residue = QuarantineResidue(delta: quarantined.delta, account: account, batch: quarantined.batch)
        let kept = try applyResidue(residue, raw: quarantined.raw, in: &txn)
        let gap = try sealBehindGap(room, stream: quarantined.stream, in: &txn)
        try txn.recordQuarantinedDelta(.room(room), failure: quarantined.failure, raw: quarantined.raw)
        let repair = try anomalies.report(.quarantined, room: room, trace: trace, in: &txn)
        return QuarantineOutcome(residue: kept, timeline: gap, repair: repair)
    }

    /// Records, for a room the store has never seen, the own membership its `join` or `leave` section states, through
    /// the own-membership machine and writer a synced section-only delta uses (DC 9.1). Without it the gap write
    /// created the room's row with the unseen default `left`: a send into a DM whose first delta was quarantined
    /// failed for good as `notJoined`, the repair's snapshot (which never decides membership) left the room `left`,
    /// and the room stayed hidden until another delta arrived. The room's encryption stays `unknown`, so a send
    /// reads the state endpoint before anything goes out (C20, C86). A room the store already knows keeps its
    /// membership: a failed delta proves nothing more than its section, and a stored `left` with a sticky
    /// `unencrypted` must not turn into a plaintext send. Invite and knock sections reach the machine through the
    /// residue's stripped state.
    private func recordFirstMembership(stated group: MembershipGroup, room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        switch group {
        case .join, .leave: break
        case .invite, .knock: return
        }
        let nid = try txn.intern(room)
        let presence = try RoomMetaStore.presence(of: nid, in: txn)
        guard case .unseen = presence else {
            return
        }
        let commit = try PendingCommit.read(in: txn)
        let meta = try RoomMetaStore.ensureRow(presence, room: room, nid: nid, commit: commit, in: &txn)
        guard case .transition(let transition) = OwnMembershipMachine.decide(prior: presence.prior, evidence: .sectionOnly(group)) else {
            return
        }
        try OwnMembershipWriter.write(transition, meta: meta, room: room, nid: nid, in: &txn)
        if transition.entersJoined {
            try OwnMembershipWriter.resetCoverageForJoin(room: room, nid: nid, commit: commit, in: &txn)
        }
    }

    /// Applies the residue in its own savepoint, keeping its items for the repair when that throws too.
    private func applyResidue(_ residue: QuarantineResidue, raw: QuarantineRaw, in txn: inout WriteTransaction) throws(StoreFailure)
        -> ResidueApplication
    {
        do {
            try txn.isolated(.room(residue.room)) { txn throws(StoreFailure) in
                if case .fail = Self.residuePoint.reach() {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "injected failure at \(Self.residuePoint.text)"))
                }
                try residue.apply(in: &txn)
            }
            return .applied
        } catch {
            guard case .isolatable = error.scope else {
                throw error
            }
            for item in residue.items {
                let value: QuarantineRaw =
                    switch raw {
                    case .plain: .plain(item.raw)
                    case .sealed: .sealed(item.raw)
                    }
                try txn.upsertQuarantineItem(.room(residue.room), key: item.key, raw: value)
            }
            return .keptForRepair(residue.items.count)
        }
    }

    /// Seals the room's live end behind a `quarantined` gap and returns what the timeline write did.
    private func sealBehindGap(_ room: RoomId, stream: QuarantineStreamEdges, in txn: inout WriteTransaction) throws(StoreFailure)
        -> MergeReport
    {
        let nid = try txn.intern(room)
        _ = try RoomMetaStore.ensureRow(try RoomMetaStore.presence(of: nid, in: txn), room: room, nid: nid, commit: try PendingCommit.read(in: txn), in: &txn)
        let slots = TimelineSlots(room: room, roomNid: nid)
        let meta = try slots.meta(txn)
        var run = MergeRun(slots: slots, meta: meta, arrival: .liveSync)
        let main = try run.mainSequence(&txn)
        let last = try slots.last(of: main, txn)
        let forward: PaginationToken? =
            switch (meta.liveEnd, stream.since) {
            case (.continuous(let epoch), .some(let since)) where epoch == stream.epoch: try Self.token(since.rawValue)
            case (.continuous, _), (.sealed, _): nil
            }
        try run.recordGap(
            after: last, in: main, role: .main, tokens: GapTokens(backward: try Self.token(stream.nextBatch.rawValue), forward: forward),
            cause: .quarantined, spacing: .adjacent, &txn)
        try run.coalesceTouchedGaps(&txn)
        try slots.updateLive(.sealed, gapSeqStep: 1, &txn)
        run.liveEnd = .broken(.sealed)
        return run.report
    }

    /// The debug crash point inside the residue's savepoint (backbone 11, DC 20.3): an armed `fail` rule makes
    /// the residue throw like a deterministic fault, so tests reach the `quarantine_item` path (BB-A14).
    private static let residuePoint = CrashPoint("sync.quarantineResidue")

    /// A sync token as a pagination token; sync tokens are valid `/messages` tokens (DC D19).
    private static func token(_ text: String) throws(StoreFailure) -> PaginationToken {
        do {
            return try PaginationToken(text)
        } catch {
            throw TimelineSlots.invariant("sync token is not a pagination token")
        }
    }
}

/// A room delta whose savepoint rolled back, with what the quarantine write needs.
package struct QuarantinedDelta: Sendable {
    /// The normalised delta.
    package let delta: RoomDelta
    /// The failure that rolled the savepoint back.
    package let failure: StoreFailure
    /// The delta's raw bytes for the `quarantine` row, sealed for an encrypted room.
    package let raw: QuarantineRaw
    /// The tokens of the response.
    package let stream: QuarantineStreamEdges
    /// The kind of batch the response is.
    package let batch: SyncBatchKind

    /// A quarantined delta from its parts.
    package init(delta: RoomDelta, failure: StoreFailure, raw: QuarantineRaw, stream: QuarantineStreamEdges, batch: SyncBatchKind) {
        self.delta = delta
        self.failure = failure
        self.raw = raw
        self.stream = stream
        self.batch = batch
    }
}

/// The tokens around a quarantined delta.
package struct QuarantineStreamEdges: Sendable, Equatable {
    /// The request's `since`; absent for a request that starts a stream.
    package let since: SyncToken?
    /// The response's `next_batch`.
    package let nextBatch: SyncToken
    /// The `continuity_epoch` of the request's stream.
    package let epoch: Int64

    /// Edges from their parts.
    package init(since: SyncToken?, nextBatch: SyncToken, epoch: Int64) {
        self.since = since
        self.nextBatch = nextBatch
        self.epoch = epoch
    }
}

/// What the quarantine write did.
package struct QuarantineOutcome: Sendable, Equatable {
    /// Whether the residue applied or was kept for the repair.
    package let residue: ResidueApplication
    /// The gap written or extended at the live end (`gapsPlaced` holds a new gap; an existing gap that took the
    /// new token keeps its ID and is not listed), for PN's ledger.
    package let timeline: MergeReport
    /// The repair it asked for.
    package let repair: AnomalyOutcome
}

/// Where a quarantined delta's residue went.
package enum ResidueApplication: Sendable, Equatable {
    /// Applied through the normal paths.
    case applied
    /// Its savepoint threw too: this many items wait in `quarantine_item` for the repair's `replay`.
    case keptForRepair(Int)
}
