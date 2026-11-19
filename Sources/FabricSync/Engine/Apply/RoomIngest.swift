internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import FabricWork

/// One room's writes inside its savepoint (DC 6.4 step 5, 5a; backbone 2.2 step 5, 2.7).
///
/// For a whole room or a final part, in order: (a, b) own membership and state (`RoomStateIngest`), with the
/// anomaly and refresh it asks for and, for a join that accepts a direct invite, the `m.direct` edit that keeps the
/// room direct (`AcceptedDirectInvites`), and for a join that accepts any invite, the report that lets the inviter's
/// history bundle be imported (`InviteJoins`, EI 1.30); (c) the timeline merge at the live end, receipts of placed events resolved,
/// bundled events stored, redactions settled; (d) receipts; (e) room account data; (f) hints; (g) EI's member
/// tracking, fed the member index's changes and the departures only the timeline of a lagging `state_after` carries
/// (`RoomStateOutcome.laggingDepartures`, DC 6.10), and the decryption of the room's encrypted events (the timeline's
/// and the events bundled in them, read back from their stored rows, so an event this delta redacted is never
/// decrypted), with any session the snapshot did not hold looked up again inside the transaction, then the placed
/// in-room verification events handed to EI's flows (EI 1.24); then the unknown senders of a partially loaded room
/// are queued for lookup (DC 9.3), and (h) the room's per-event and per-room projections run inside the savepoint,
/// so a throw anywhere rolls back this room only. A state part applies its state events, its members' tracking and
/// other users' receipts, and its room's projections.
///
/// A bootstrap chunk takes the same path with snapshot semantics: newer stream keys win, own membership is never
/// changed, its timeline merges only where it overlaps events already in main, and nothing is quarantined.
struct RoomIngest {
    /// The account.
    let account: UserId
    /// EI's ingest.
    let crypto: CryptoIngest
    /// Hands placed in-room verification events to EI.
    let verification: InRoomVerificationIngest
    /// Records anomalies and queues repairs.
    let anomalies: RoomAnomalies
    /// Creates the refresh and sender-lookup intents.
    let creator: IntentCreator
    /// Queues the `m.direct` edit of a direct invite whose join the stream delivered.
    let documents: SharedDocumentImport
    /// How such an invite stays direct (a guest holds it locally, DC 9.10).
    let acceptance: DirectAcceptance
    /// The post-merge writes.
    let settlement: SyncRoomSettlement

    /// Applies a whole room or the final part of an oversized room; `readBack` is the own membership the engine read
    /// back for a delta that contradicts the stored one (`RoomStateIngest.needsOwnMembershipRead`).
    func apply(
        _ unit: RoomUnit, delivery: ApplyDelivery, prepared: PreparedDecryptions, readBack: OwnMembership?, ledger: ResponseLedger,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> RoomIngestOutcome {
        let delta = unit.delta
        let room = delta.room
        let listing: DirectListing
        let invite: PendingInvite
        if case .join = delta.section {
            listing = try AcceptedDirectInvites.pendingListing(of: room, account: account, in: txn)
            invite = try InviteJoins.pendingInvite(of: room, in: txn)
        } else {
            listing = .notNeeded
            invite = .none
        }
        let state = try RoomStateIngest(account: account).apply(delta, from: delivery.stateDelivery, readBack: readBack, in: &txn)
        try followUp(state, delta: delta, delivery: delivery, in: &txn)
        try AcceptedDirectInvites.list(listing, after: state.membership, acceptance: acceptance, documents: documents, trace: delivery.trace, in: &txn)
        if case .stream(let response) = delivery {
            try InviteJoins.report(invite, room: room, after: state.membership, at: response.serverTime, in: &txn)
        }
        try restoreCoverageBeforeParts(state, delta: delta, delivery: delivery, in: &txn)
        let events = SyncTimelineEvents(delta.timeline.events, room: room)
        let arrival = delivery.arrival
        let merge = try mergeTimeline(events, delta: delta, delivery: delivery, arrival: arrival, in: &txn)
        let stateEvents = delta.state.block.events.compactMap { decoded -> EventId? in
            guard case .valid(let event, _) = decoded else {
                return nil
            }
            return event.eventId
        }
        let settled = try settlement.settle(merge, timeline: events, stateEvents: stateEvents, room: room, arrival: arrival, in: &txn)
        try appendThreads(events, room: room, merge: merge, delivery: delivery, in: &txn)
        try ReceiptIngest(account: account).apply(delta.receipts.compactMap(\.validEntry), room: room, in: &txn)
        try RoomAccountDataIngest.apply(delta.accountData, room: room, account: account, in: &txn)
        try ServerHintWrites.write(delta.hints, room: room, in: &txn)
        try crypto.applyMembershipChanges(
            MembershipChanges(
                encryption: state.encryption.after.knowledge, transitions: (state.memberChanges + state.laggingDepartures).map(\.transition),
                timeline: delta.timeline.limited == .limited ? .limited : .continuous),
            room: room, in: &txn)
        let refs = try EncryptedEventRefs.stored(events.ids + settled.bundled, room: room, in: txn)
        if !refs.isEmpty {
            _ = try crypto.decryptRoomEvents(refs, room: room, prepared: prepared, in: &txn)
        }
        try verification.handOver(events, merge: merge, room: room, delivery: delivery, in: &txn)
        let names = SenderLookups(creator: creator)
        try names.queue(senders: events.events.map(\.sender), room: room, trace: delivery.trace, in: &txn)
        if merge != nil, case .join = delta.section, case .unencrypted = state.encryption.after {
            try names.queueMentions(in: events.envelopes, room: room, own: account, trace: delivery.trace, txn: &txn)
        }
        let planned = try plan(room, membership: state, delivery: delivery, ledger: ledger, in: &txn)
        try txn.runProjections([.perEvent, .perRoom], restrictedTo: .room(room))
        try detectAfterProjections(room, delivery: delivery, in: &txn)
        return RoomIngestOutcome(planned: planned, malformed: events.malformed)
    }

    /// Applies one state part of an oversized room. A stream delta's first part first keeps the room's member
    /// coverage durably (`PartsCoverageStore`), which the room's final part restores: the part itself marks the list
    /// partial, and the response may be requested again after a kill between its parts.
    func apply(_ unit: StatePartUnit, delivery: ApplyDelivery, in txn: inout WriteTransaction) throws(StoreFailure) {
        let part = unit.part
        if part.index == 0, case .stream = delivery, case .delta = unit.scope, case .interned(let nid) = try txn.lookup(part.room),
            case .known(let meta) = try RoomMetaStore.presence(of: nid, in: txn)
        {
            try PartsCoverageStore.keep(meta.memberCoverage, nid: nid, in: &txn)
        }
        let outcome = try RoomStateIngest(account: account).apply(part, scope: unit.scope, from: delivery.stateDelivery, in: &txn)
        try crypto.applyMembershipChanges(
            MembershipChanges(encryption: outcome.encryption.knowledge, transitions: outcome.memberChanges.map(\.transition), timeline: .continuous),
            room: part.room, in: &txn)
        try ReceiptIngest(account: account).apply(part.othersReceipts.compactMap(\.validEntry), room: part.room, in: &txn)
        try txn.runProjections([.perEvent, .perRoom], restrictedTo: .room(part.room))
    }

    /// The anomaly, the targeted own-membership read and the state refresh a stream application asks for (DC 6.9, 9.1).
    private func followUp(_ state: RoomStateOutcome, delta: RoomDelta, delivery: ApplyDelivery, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .stream(let response) = delivery else {
            return
        }
        if let anomaly = AnomalyDetectors.ingestAnomaly(of: state) {
            try anomalies.report(anomaly, room: delta.room, trace: response.trace, in: &txn)
        }
        if case .mismatch(let mismatch) = state.membership {
            try VerifyOwnMembershipKind.enqueue(delta.room, stored: mismatch.stored, creator: creator, trace: response.trace, in: &txn)
        }
        if case .needed = state.refresh {
            _ = try RefreshRoomStateKind.enqueue(delta.room, creator: creator, trace: response.trace, in: &txn)
        }
    }

    /// A stream delta applied in parts proves nothing new about coverage: the coverage kept before its first part
    /// comes back (DC 6.7) as a whole delta would leave it, so a complete list the delta shows stale
    /// (`MemberListEvidence`) comes back partial: a join that only the delta's timeline carries is still missing from
    /// the list, and no encrypted send may share a key before the members are read again (DC 6.10). The kept row is taken by
    /// the room's final part, or by the whole room when the response requested again after a kill between parts
    /// carries the room whole; it is dropped unused when the delta changed the own membership or carried a complete
    /// snapshot, which write coverage of their own.
    ///
    /// The coverage is written at this commit, a complete list as complete as of now, so the room's member coverage
    /// commit is never older than the parts' own marks: a member read planned before this commit is answered at the
    /// position stored before the response, older than the member keys the earlier parts wrote, and plans again
    /// (`MemberCapture.admits`). None is planned while the parts are applied (`PartsCoverageStore.holds`).
    private func restoreCoverageBeforeParts(_ state: RoomStateOutcome, delta: RoomDelta, delivery: ApplyDelivery, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        guard case .stream = delivery else {
            return
        }
        let nid = try txn.intern(delta.room)
        guard let before = try PartsCoverageStore.take(nid: nid, in: &txn), case .delta = delta.state.scope, case .unchanged = state.membership else {
            return
        }
        let commit = try PendingCommit.read(in: txn)
        let restored: Completeness =
            switch (before, state.memberList) {
            case (.complete, .stale): .partial(.partialData)
            case (.complete, .consistent): .complete(asOf: commit)
            case (.partial, _): before
            }
        try RoomMetaStore.updateMemberCoverage(restored, commit: commit, room: delta.room, nid: nid, in: &txn)
    }

    /// Merges the room's timeline at the live end (DC 7.3): the stream with the evidence `limited` and the live end
    /// give; a bootstrap chunk only where it overlaps events already placed in main, dropping it otherwise (DC 6.5).
    private func mergeTimeline(
        _ events: SyncTimelineEvents, delta: RoomDelta, delivery: ApplyDelivery, arrival: Arrival, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> MergeOutcome? {
        let limited = delta.timeline.limited == .limited
        guard !events.events.isEmpty || limited else {
            return nil
        }
        let edges = SyncTimelineEdges(timeline: delta.timeline, since: delivery.since, epoch: delivery.epoch.value)
        let batch: ServerOrderedBatch
        do {
            batch = try ServerOrderedBatch(room: delta.room, events: events.events, arrival: arrival, edges: .sync(edges))
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a normalised timeline repeated an event"))
        }
        let evidence: ContinuityEvidence
        switch delivery {
        case .stream:
            evidence = ContinuityEvidence.ofSync(edges, eventCount: events.events.count, liveEnd: try TimelineMerge.liveEnd(of: delta.room, in: txn))
        case .bootstrap:
            guard try BootstrapOverlap.overlaps(events.ids, room: delta.room, in: txn) else {
                return nil
            }
            evidence = .none
        }
        return try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn)
    }

    /// Appends the batch's thread replies to the live ends of their threads (DC 7.3 step 5, 8.5 "Live appends"):
    /// a thread contiguous with the room's live end continues, any other first gets a thread gap from this
    /// response's `next_batch`. Only the stream appends; a bootstrap chunk's overlap merge places nothing new at a
    /// thread's live end.
    private func appendThreads(_ events: SyncTimelineEvents, room: RoomId, merge: MergeOutcome?, delivery: ApplyDelivery, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        guard case .stream(let response) = delivery, merge != nil else {
            return
        }
        let replies = events.envelopes.compactMap { event -> ThreadLiveReply? in
            guard case .present(let relation) = RelatesTo.read(from: event.content), case .thread(let root, _)? = relation.relation else {
                return nil
            }
            return ThreadLiveReply(event: event.eventId, root: root)
        }
        guard !replies.isEmpty, let capture = try MemberCapture.read(try txn.intern(room), in: txn) else {
            return
        }
        try ThreadOrder.appendLive(
            replies, batch: ThreadLiveBatch(room: room, nextBatch: response.nextBatch, liveGapSequence: capture.liveGapSeq), in: &txn)
    }

    /// The skeleton plans each joined room it applies for the bootstrap job; a chunk marks its room done.
    private func plan(_ room: RoomId, membership: RoomStateOutcome, delivery: ApplyDelivery, ledger: ResponseLedger, in txn: inout WriteTransaction)
        throws(StoreFailure) -> Bool
    {
        switch delivery {
        case .stream(let response):
            guard case .skeleton = response.kind, case .joined = membership.membership.finalMembership else {
                return false
            }
            try BootstrapPlanStore.plan(room, priority: Int64(ledger.plannedRooms), in: &txn)
            return true
        case .bootstrap:
            try BootstrapPlanStore.markDone(room, in: &txn)
            return false
        }
    }

    /// The per-room detectors that read the room's rows after its projections (DC 6.9): `memberCountMismatch` and
    /// `missingCreate`.
    private func detectAfterProjections(_ room: RoomId, delivery: ApplyDelivery, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .stream(let response) = delivery else {
            return
        }
        if let anomaly = try AnomalyDetectors.observeMemberCount(of: room, in: &txn) {
            try anomalies.report(anomaly, room: room, trace: response.trace, in: &txn)
        }
        if case .missingCreate? = try AnomalyDetectors.storedStateAnomaly(of: room, in: txn) {
            try anomalies.report(.missingCreate, room: room, trace: response.trace, in: &txn)
        }
    }
}

/// What one room's application decided.
struct RoomIngestOutcome {
    /// Whether the room was planned for the bootstrap job.
    let planned: Bool
    /// The malformed items of the room's timeline, for the unit's `error` line (PN-S15).
    let malformed: MalformedTimelineItems
}

/// Whether a bootstrap chunk's timeline overlaps the room's main sequence (DC 6.5 "Timeline by overlap only").
enum BootstrapOverlap {
    /// Whether any of `events` is already placed in `room`'s main sequence.
    static func overlaps(_ events: [EventId], room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .interned(let roomNid) = try txn.lookup(room) else {
            return false
        }
        for event in events {
            guard case .interned(let reference) = try txn.lookup(event), reference.container == roomNid else {
                continue
            }
            if try txn.query(MainPlacementQuery.ofEvent, Parameters(reference.nid, roomNid)).first != nil {
                return true
            }
        }
        return false
    }
}

/// The delivery's semantics for the state writer and the merge.
extension ApplyDelivery {
    /// The state writer's delivery.
    var stateDelivery: StateDelivery {
        switch self {
        case .stream(let response): .stream(response.kind)
        case .bootstrap(let chunk): .fetchedSnapshot(issuedAt: chunk.issuedAt)
        }
    }

    /// The arrival new events record.
    var arrival: Arrival {
        switch self {
        case .stream(let response): Arrival(stream: response.kind)
        case .bootstrap: .snapshot
        }
    }

    /// The request's `since`.
    var since: SyncToken? {
        switch self {
        case .stream(let response): response.planned.since
        case .bootstrap: nil
        }
    }

    /// The continuity epoch the timeline evidence compares with.
    var epoch: ContinuityEpoch {
        switch self {
        case .stream(let response): response.planned.epoch
        case .bootstrap(let chunk): chunk.epoch
        }
    }

    /// The trace of the response.
    var trace: TraceID {
        switch self {
        case .stream(let response): response.trace
        case .bootstrap(let chunk): chunk.trace
        }
    }
}

/// EI's view of DC's values.
extension RoomEncryption {
    /// What EI knows about the room's encryption for member tracking (EI 1.14).
    var knowledge: RoomEncryptionKnowledge {
        switch self {
        case .encrypted: .encrypted
        case .unencrypted: .unencrypted
        case .unknown: .unknown
        }
    }
}

/// A member index change as EI's transition.
extension MemberChange {
    /// The transition.
    var transition: MembershipTransition {
        MembershipTransition(user: user, before: before.presence, after: after.presence)
    }
}

/// A member index state as EI's presence.
extension MemberIndexState {
    /// The presence.
    var presence: MemberPresence {
        switch self {
        case .absent: .absent
        case .present(let membership): .present(membership)
        }
    }
}

/// The membership a decision leaves.
extension OwnMembershipDecision {
    /// The membership after the decision.
    var finalMembership: OwnMembership {
        switch self {
        case .transition(let transition): transition.to
        case .unchanged(let membership): membership
        case .mismatch(let mismatch): mismatch.stored
        }
    }
}

/// The value of a valid receipt.
extension Decoded where Value == ReceiptEntry {
    /// The entry, when valid.
    var validEntry: ReceiptEntry? {
        guard case .valid(let entry, _) = self else {
            return nil
        }
        return entry
    }
}

/// Whether an event is placed in a room's main sequence.
private enum MainPlacementQuery: StoreQuery {
    /// One event.
    case ofEvent

    /// The event and the room.
    typealias Bindings = Parameters<EventNid, RoomNid>
    /// A match.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT ti.event_nid FROM timeline_item AS ti JOIN timeline_sequence AS ts ON ts.sequence_id = ti.sequence_id
        WHERE ti.event_nid = ?1 AND ts.room_nid = ?2 AND ts.role = 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per event of a bootstrap chunk.
    var heat: StatementHeat { .hot }
}
