internal import FabricCore
internal import FabricPush
internal import FabricStore
internal import FabricSync
internal import os

/// Step 11 of PN 1.7.4 and PN 1.7.7: gap work for every gap placed at or above the horizon in a room whose events
/// can notify, the continuation rule in each notification gap-fill page, and the gap work's fate when DC closes,
/// coalesces or gives up on its gap.
extension LedgerPass {
    /// Updates the room's gap work after a transaction that touched its timeline.
    mutating func gapWork(room: RoomNid, roomId: RoomId, main: SequenceID, horizon: HorizonRow?, placed: [PlacedEvent], in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let gaps = try TimelineReads.gaps(of: main, in: txn)
        let byGap = Dictionary(gaps.map { ($0.gap, $0) }, uniquingKeysWith: { first, _ in first })
        var rows = try txn.query(GapWorkQuery.ofRoom, room)
        for row in rows.sorted(by: { $0.originCommit < $1.originCommit }) {
            if let gap = byGap[row.gap] {
                if gap.fill == .unavailable {
                    try endWork(row, end: .gapUnavailable, roomId: roomId, in: &txn)
                }
                continue
            }
            try followVanishedGap(row, main: main, byGap: byGap, roomId: roomId, in: &txn)
        }
        rows = try txn.query(GapWorkQuery.ofRoom, room)
        if case .gapFillPage = origin {
            try continueFill(rows: rows, main: main, byGap: byGap, horizon: horizon, placed: placed, room: room, roomId: roomId, in: &txn)
        }
        guard let horizon else {
            return
        }
        let worked = Set(try txn.query(GapWorkQuery.ofRoom, room).map(\.gap))
        let notifiable = PushEvaluator().notifiability(of: roomId, rules: account.rules)
        for gap in gaps where gap.insertedCommit == commit && horizon.admits(gap.key) {
            try recordArrivalGap(room: room, in: &txn)
            guard gap.fill != .unavailable, !worked.contains(gap.gap) else {
                continue
            }
            if case .possible = notifiable {
                try createWork(for: gap, room: room, roomId: roomId, placed: placed, in: &txn)
            } else if journalFillsGaps {
                try createWork(for: gap, room: room, roomId: roomId, placed: placed, in: &txn)
            }
        }
    }

    /// Inserts the work row of a placed gap and marks its gap-fill intent for creation (PN 1.7.7 rule 1).
    private mutating func createWork(for gap: MainGap, room: RoomNid, roomId: RoomId, placed: [PlacedEvent], in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let facts = try facts(of: room, in: txn)
        let priority: GapPriority
        if facts.roomSize == .twoMembers {
            priority = .twoMemberRoom
        } else if try batchHasHighlight(room: room) {
            priority = .highlightInBatch
        } else {
            priority = .other
        }
        let intent = IntentID.random()
        try txn.execute(
            GapWorkWrite.insert, Parameters(intent.bytes, room, gap.gap, gap.key, priority, commit, Int64(0), episode?.id), effect: CandidateStore.effect(roomId))
        try NotifyWorkJob.markGapFill(intent: intent, in: &txn)
    }

    /// Whether a candidate of this transaction in `room` highlights.
    private func batchHasHighlight(room: RoomNid) throws(StoreFailure) -> Bool {
        drafts.contains { draft in
            guard draft.request.group.room == room, case .live(.highlight, _) = draft.claim else {
                return false
            }
            return true
        }
    }

    /// The work row of a gap that no longer exists: re-pointed to the older adjacent gap that survived a coalescing
    /// (DC 7.3: the survivor keeps its ID and sits directly before the deleted gap's key, created before this
    /// commit), or deleted when its gap was closed (PN 1.7.7 rules 4 and 5).
    private mutating func followVanishedGap(_ row: GapWorkRow, main: SequenceID, byGap: [GapID: MainGap], roomId: RoomId, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        var key = row.gapKey
        var survivor: MainGap?
        while let item = try TimelineReads.item(before: key, in: main, in: txn) {
            if item.kind == .event, item.insertedCommit == commit {
                key = item.key
                continue
            }
            if let gap = item.gap, let found = byGap[gap], found.createdCommit < commit {
                survivor = found
            }
            break
        }
        guard let survivor else {
            try endWork(row, end: .gapClosed, roomId: roomId, in: &txn)
            return
        }
        guard let other = try txn.query(GapWorkQuery.ofRoom, row.room).first(where: { $0.gap == survivor.gap && $0.intent != row.intent }) else {
            try txn.execute(
                GapWorkWrite.update,
                Parameters(row.intent.bytes, row.room, survivor.gap, survivor.key, row.priority, row.originCommit, row.pagesDone, row.episode),
                effect: CandidateStore.effect(roomId))
            return
        }
        let keepOther = other.priority < row.priority || (other.priority == row.priority && other.originCommit <= row.originCommit)
        let kept = keepOther ? other : row
        let dropped = keepOther ? row : other
        let newer = row.originCommit >= other.originCommit ? row : other
        let older = row.originCommit >= other.originCommit ? other : row
        try txn.execute(GapWorkDelete.byIntent, dropped.intent.bytes, effect: CandidateStore.effect(roomId))
        try txn.execute(
            GapWorkWrite.update,
            Parameters(kept.intent.bytes, kept.room, survivor.gap, survivor.key, kept.priority, kept.originCommit, kept.pagesDone, newer.episode ?? older.episode),
            effect: CandidateStore.effect(roomId))
        try endEpisodeIfDone(dropped.episode, in: &txn)
    }

    /// Notes, before the page's candidates are decided, the episode of the work row whose gap a gap-fill page
    /// filled: the gap item directly before the page's oldest placed event, or the room's only work row when the
    /// page closed its gap.
    mutating func notePageWork(room: RoomNid, main: SequenceID, placed: [PlacedEvent], in txn: borrowing WriteTransaction) throws(StoreFailure) {
        guard case .gapFillPage = origin, let oldest = placed.first else {
            return
        }
        let rows = try txn.query(GapWorkQuery.ofRoom, room)
        let gap = try TimelineReads.item(before: oldest.placement.key, in: main, in: txn)?.gap
        guard let row = rows.first(where: { $0.gap == gap }) ?? (rows.count == 1 ? rows.first : nil) else {
            return
        }
        pageEpisodes[room] = row.episode
    }

    /// The continuation rule of the work row whose gap this gap-fill page filled (PN 1.7.7 rule 4).
    private mutating func continueFill(
        rows: [GapWorkRow], main: SequenceID, byGap: [GapID: MainGap], horizon: HorizonRow?, placed: [PlacedEvent], room: RoomNid, roomId: RoomId,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        guard let oldest = placed.first, let before = try TimelineReads.item(before: oldest.placement.key, in: main, in: txn), let gap = before.gap,
            let row = rows.first(where: { $0.gap == gap })
        else {
            return
        }
        var joinPlaced = lateJoins.contains(room)
        for event in placed where try OwnJoinClassifier.kind(of: event.event, ownUser: configuration.account, in: txn) == .transition {
            joinPlaced = true
        }
        let pagesDone = row.pagesDone &+ GapFillBatch.units(placing: placed.count)
        let facts = GapPageFacts(
            gap: byGap[gap].map { $0.fill == .unavailable ? .unavailable : .open } ?? .closed, ownJoin: joinPlaced ? .placed : .notPlaced,
            oldestAge: StoredAge.of(oldest.event, window: .unobserved), pagesDone: Int(pagesDone))
        switch GapContinuation.decide(facts, priority: row.priority, policy: configuration.policy) {
        case .continues(let priority):
            try txn.execute(
                GapWorkWrite.update,
                Parameters(row.intent.bytes, row.room, row.gap, row.gapKey, priority, row.originCommit, pagesDone, row.episode),
                effect: CandidateStore.effect(roomId))
        case .ends(let end):
            try endWork(row, end: end, roomId: roomId, in: &txn)
        }
    }

    /// Deletes a work row (its intent then finds no row and ends, DC 7.4); a gap that may still hold eligible events
    /// marks the room's summary "More messages" (PN 1.7.7 rule 6); an episode left applied with no gap work ends.
    private mutating func endWork(_ row: GapWorkRow, end: GapWorkEnd, roomId: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(GapWorkDelete.byIntent, row.intent.bytes, effect: CandidateStore.effect(roomId))
        switch end {
        case .safetyCap, .gapUnavailable: summaries.moreMessages(room: row.room, roomId: roomId)
        case .gapClosed, .reachedOwnJoin, .olderThanNotifyMaxAge: break
        }
        try endEpisodeIfDone(row.episode, in: &txn)
    }

    /// Notes an episode that may have lost its last gap work; it is deleted at the end of the transaction, after the
    /// page's candidates were ranked under its budget, when it is applied and holds no gap work (PN 1.7.5).
    private mutating func endEpisodeIfDone(_ episodeId: Int64?, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard let episodeId, episodeId != episode?.id else {
            return
        }
        episodesToEnd.insert(episodeId)
    }
}
