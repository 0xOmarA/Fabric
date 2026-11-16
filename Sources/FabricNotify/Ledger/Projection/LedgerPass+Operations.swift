internal import FabricCore
internal import FabricPush
internal import FabricStore
internal import FabricVoIP

/// The decisions of the ledger's own transactions: deadlines, ring resumption after an owner change, and the
/// reconciler's dismissals and rejections.
extension LedgerPass {
    /// Applies one due deadline.
    mutating func deadline(_ deadline: LedgerDeadline, in txn: inout WriteTransaction) throws(StoreFailure) {
        switch deadline {
        case .decryptionGrace(let room, let event), .contextGrace(let room, let event):
            try graceExpired(room: room, event: event, in: &txn)
        case .updateGrace(let room, let event):
            try updateGraceExpired(room: room, event: event, in: &txn)
        case .ringReAlert(let room, let callId):
            guard let ring = try txn.query(RingQuery.byCall, Parameters(room, callId)).first, ring.state == .ringing,
                let presented = try txn.query(PresentedQuery.byIdentifier, try builder.identifier(.ring(room: room, invite: ring.invite)).rawValue).first,
                let request = try PresentedPayload.request(of: presented, in: txn)
            else {
                return
            }
            try decisions.reAlert(request, in: &txn)
        case .ringEnd(let room, let callId):
            guard let ring = try txn.query(RingQuery.byCall, Parameters(room, callId)).first, ring.state != .ended,
                case .interned(let roomId) = try txn.identifier(of: room)
            else {
                return
            }
            try stopRing(ring, outcome: .expired, record: try record(of: ring, roomId: roomId, in: txn), roomId: roomId, in: &txn)
        case .alertExpiry(let key):
            try withdrawAlert(key, in: &txn)
        }
    }

    /// A grace expired (PN 1.7.6): an undecryptable live candidate whose envelope notifies is presented as a
    /// placeholder (a silent envelope keeps it waiting); an undetermined one is decided with its provisional
    /// decision, preferring an extra notification to a missed one; a message held for its sender's device list is
    /// presented with the authenticity it has now, a catch-up one with the individual present its ranking granted. Candidates inherited from a previous owner, whose
    /// arrival this owner never saw, are treated as expired by its first deadline transaction, and what it presents
    /// for them is silent: like a late decision, a present sounds only while its owner remembers the arrival, so an
    /// owner change never sounds for a message of unknown age, and a key arriving after the handover never meets a
    /// sounding placeholder (CR-W7-12).
    private mutating func graceExpired(room: RoomNid, event: EventNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard let row = try txn.query(CandidateQuery.bySubject, Parameters(room.value, event.value)).first,
            row.state == .awaitingDecryption || row.state == .awaitingContext, case .interned(let roomId) = try txn.identifier(of: room),
            let stored = try EventReads.event(event, in: txn), case .interned(let sender) = try txn.identifier(of: stored.sender),
            let meta = try TimelineReads.meta(of: room, in: txn)
        else {
            return
        }
        let firstDraft = drafts.count
        let remembered: ArrivalMemory = memory.arrival(of: CandidateKey(room: row.room, subject: row.subject)) == nil ? .inherited : .remembered
        defer {
            if remembered == .inherited {
                silenceLiveDrafts(from: firstDraft)
            }
        }
        var reduction = RoomReduction(room: room, roomId: roomId, account: configuration.account, membership: meta.membership)
        if meta.membership != .joined || stored.redaction == .redacted || account.ignoredNids.contains(stored.sender) {
            try end(row, roomId: roomId, withdrawal: .membershipEnded, suppression: .notApplicable, in: &txn)
            return
        }
        if try reduction.coverage(order: row.order, thread: row.threadRoot, in: txn) != nil {
            try settle(row.with(state: .suppressed(.readBeforeShown)), roomId: roomId, in: &txn)
            return
        }
        let facts = try facts(of: room, in: txn)
        guard
            let evaluation = try LedgerEvaluation.evaluate(
                stored, roomId: roomId, sender: sender, account: account, roomFacts: facts, plaintext: configuration.plaintext,
                ownUser: configuration.account, in: txn)
        else {
            return
        }
        try settleArrivalMention(of: event, evaluation: evaluation, in: &txn)
        guard row.state == .awaitingContext || evaluation.form == .undecryptable else {
            let state = try decide(row, event: stored, sender: sender, evaluation: evaluation, roomId: roomId, facts: facts, provisional: .whenUndetermined, in: &txn)
            try settle(row.with(state: state), roomId: roomId, in: &txn)
            return
        }
        guard let presentation = evaluation.provisionalPresentation else {
            if evaluation.form != .undecryptable {
                try settle(row.with(state: .suppressed(.silentByRules)), roomId: roomId, in: &txn)
            }
            return
        }
        guard state.delivery == .on else {
            try settle(row.with(state: .suppressed(.deviceDeliveryOff)), roomId: roomId, in: &txn)
            return
        }
        if row.arrival == .catchUp, row.state == .awaitingContext {
            let state = try presentHeldGrant(row, event: stored, sender: sender, evaluation: evaluation, presentation: presentation, facts: facts, in: &txn)
            try settle(row.with(state: state), roomId: roomId, in: &txn)
            return
        }
        if row.arrival == .catchUp {
            summaries.join(row.key, roomId: roomId, highlight: presentation.highlight)
            return
        }
        // The person opened the conversation while the message waited: they are reading it now (PN 1.7.9).
        if try isFocused(on: row, roomId: roomId, in: txn) {
            try settle(row.with(state: .suppressed(.focused)), roomId: roomId, in: &txn)
            return
        }
        try draftPresent(row, event: stored, sender: sender, evaluation: evaluation, presentation: presentation, facts: facts, claim: .live(presentation.highlight, presentation.sound), in: &txn)
        try settle(row.with(state: evaluation.form == .undecryptable ? .placeholderShown : .shown(.individual)), roomId: roomId, in: &txn)
    }

    /// The context grace of a placeholder's update held for its sender's device list expired (PN 1.7.6): the update is
    /// posted with the authenticity the message has now, `notCrossSigned` (the strict reading) while the list still
    /// waits. A placeholder no longer held (its update posted when the list arrived, or withdrawn) is left as it is.
    private mutating func updateGraceExpired(room: RoomNid, event: EventNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        memory.releaseUpdate(CandidateKey(room: room, subject: event.value))
        guard let row = try txn.query(CandidateQuery.bySubject, Parameters(room.value, event.value)).first, row.state == .placeholderShown,
            case .interned(let roomId) = try txn.identifier(of: room)
        else {
            return
        }
        try reevaluate(row, roomId: roomId, senderDevices: .expired, in: &txn)
    }

    /// Makes the live drafts from `index` on silent (rings keep their sound).
    private mutating func silenceLiveDrafts(from index: Int) {
        for position in drafts.indices where position >= index {
            if case .live = drafts[position].claim {
                drafts[position] = PresentDraft(request: drafts[position].request, lane: drafts[position].lane, claim: .silent)
            }
        }
    }

    /// Resumes or ends each open ring after an owner change.
    mutating func resumeRings(homeserverNow: Knowledge<ServerInstant>, in txn: inout WriteTransaction) throws(StoreFailure) -> [RingResumption] {
        var resumed: [RingResumption] = []
        for ring in try txn.query(OpenRingsQuery.all, NoBindings()) {
            guard case .interned(let roomId) = try txn.identifier(of: ring.room) else {
                continue
            }
            if case .known(let now) = homeserverNow, case .at(let end) = ring.end {
                let remaining = now.duration(to: end)
                if remaining >= RingDecider.minimumRemaining {
                    resumed.append(RingResumption(room: ring.room, callId: ring.callId, remaining: remaining))
                    continue
                }
            }
            try stopRing(ring, outcome: .expired, record: try record(of: ring, roomId: roomId, in: txn), roomId: roomId, in: &txn)
        }
        return resumed
    }

    /// Records one dismissal the reconciler learned.
    mutating func dismissed(_ identifier: NotificationIdentifier, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard let presented = try txn.query(PresentedQuery.byIdentifier, identifier.rawValue).first, try decisions.dismiss(identifier, in: &txn) else {
            return
        }
        guard let parts = try? identifier.parts else {
            return
        }
        switch parts.subject {
        case .summary(let room, let generation):
            guard let summary = try txn.query(SummaryQuery.ofRoom, room).first, summary.generation == generation, summary.state == .shown,
                case .interned(let roomId) = try txn.identifier(of: room)
            else {
                return
            }
            try txn.execute(
                SummaryWrite.upsert, Parameters(room, generation, summary.counted, summary.highlights, summary.more, SummaryState.dismissed),
                effect: CandidateStore.effect(roomId))
            let given = presented.added?.revision ?? 0
            for member in try txn.query(CandidateQuery.ofSummaryGeneration, Parameters(room.value, generation)) where (member.summary?.revision ?? 0) > given {
                guard case .interned(let sender) = try txn.identifier(of: try senderNid(of: member, in: txn)) else {
                    continue
                }
                let highlight = try rankingView(member, sender: sender, roomId: roomId, in: &txn)?.highlight ?? .plain
                summaries.join(member.key, roomId: roomId, highlight: highlight)
            }
        case .alert(_, let digest, let generation):
            try endAlert(digest: digest, generation: generation, state: .dismissed, in: &txn)
        case .event, .invite, .ring, .missedCall:
            return
        }
    }

    /// Records one rejection the reconciler decided.
    mutating func rejected(_ rejection: PresentedRejection, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard try decisions.reject(rejection.identifier, reason: rejection.reason, in: &txn), let parts = try? rejection.identifier.parts else {
            return
        }
        switch parts.subject {
        case .summary(let room, let generation):
            guard let summary = try txn.query(SummaryQuery.ofRoom, room).first, summary.generation == generation,
                case .interned(let roomId) = try txn.identifier(of: room)
            else {
                return
            }
            try txn.execute(
                SummaryWrite.upsert, Parameters(room, generation, summary.counted, summary.highlights, summary.more, SummaryState.withdrawn),
                effect: CandidateStore.effect(roomId))
        case .alert(_, let digest, let generation):
            try endAlert(digest: digest, generation: generation, state: .withdrawn, in: &txn)
        case .event, .invite, .ring, .missedCall:
            return
        }
    }

    /// Moves the alert generation an identifier names to `state`.
    private func endAlert(digest: AlertKeyDigest, generation: Int64, state: AlertState, in txn: inout WriteTransaction) throws(StoreFailure) {
        for alert in try txn.query(AlertsQuery.all, NoBindings()) where AlertKeyDigest(of: alert.key) == digest && alert.generation == generation {
            try RingAlertStore.write(
                AlertRow(key: alert.key, room: alert.room, generation: generation, state: state, shownAt: alert.shownAt, expiresAt: alert.expiresAt), in: &txn)
        }
    }

    /// The call record of a ring.
    private func record(of ring: RingRow, roomId: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> CallRecord? {
        guard let call = try? CallID(ring.callId), case .known(let record) = try CallStateReader(ownUser: configuration.account).record(CallKey(room: roomId, call: call), in: txn)
        else {
            return nil
        }
        return record
    }
}

/// Reads every alert (a handful of rows: one per open flow or intent and one per quarantined room).
enum AlertsQuery: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = AlertRow

    /// The SQL.
    var sql: StaticString { "SELECT alert_key, kind, room_nid, generation, state, shown_at, expires_at FROM notify_alert" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Whether the owner deciding a candidate saw it arrive (PN 1.7.6).
private enum ArrivalMemory: Sendable, Equatable {
    /// This owner placed it and still holds its arrival instant.
    case remembered
    /// A previous owner placed it: no arrival instant.
    case inherited
}
