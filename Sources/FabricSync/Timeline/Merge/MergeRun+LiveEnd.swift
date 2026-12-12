internal import FabricCore
internal import FabricProtocol
internal import FabricStore

/// The live-end site of a merge (DC 7.3, 6.8).
extension MergeRun {
    /// Merges a sync room timeline after main's live end (DC 7.3, 6.8).
    ///
    /// The live end is always an anchor (attack R2-INTEGRITY-01): every island holding a known event of the
    /// batch is spliced after main's last item before the batch is placed, so no batch event can stay in an
    /// island and main never shows the events before and after the batch as contiguous. The live end is closed
    /// when the evidence is `streamContinuous` or the batch holds main's newest event; otherwise a gap (or a
    /// boundary, without `prev_batch`) is recorded after main's previous last item and `live_gap_seq` moves on.
    ///
    /// A batch that holds an event already in main without holding its newest one was overtaken by a
    /// permalink: a `/context` fetched after the response was built reached past the batch and joined main
    /// first. The batch then overlaps main by event ID, which DC 7.3 counts as contiguity, so it records no gap
    /// either; its unknown events go next to their known neighbours, and the live end stays sealed until a
    /// batch holds main's newest event (the refinement of DC 7.3's live-end row for this race).
    ///
    /// An event of main that the batch repeats right after unknown events, while an event or a boundary already
    /// precedes it in main, anchors nothing before it (`withRepeatedAnchorsAhead`): the stream delivered it before, so
    /// nothing the stream delivers now can belong before it, and the batch's unknown events are placed after it. A run
    /// that the server withheld from the stream while the account ignored its sender is the exception: the stream never
    /// delivered it, so it goes before the event, where the server's order puts it.
    mutating func mergeAtLiveEnd(
        _ resolved: [BatchEntry], batch: ServerOrderedBatch, edges: SyncTimelineEdges, evidence: LiveEndEvidence,
        _ txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let main = try mainSequence(&txn)
        let previousLast = try slots.last(of: main, txn)
        let previousNewest = try slots.newestEvent(of: main, txn)?.event
        let anchored = try withRepeatedAnchorsAhead(resolved, txn)
        let overlapsMain = anchored.contains { entry in
            entry.nid == previousNewest || entry.position?.role == .main
        }
        let spliced = try spliceIslands(of: anchored, after: previousLast, into: main, &txn)
        var entries = try refreshed(anchored, txn)
        let closed: Bool =
            switch evidence {
            case .streamContinuous: true
            case .none: overlapsMain
            }
        if !closed {
            try recordLiveEndBreak(after: previousLast, splicedFirst: spliced.first, batch: batch, edges: edges, main: main, &txn)
        }
        entries = try placeUnknownRuns(entries, site: .endOf(main, .main), &txn)
        try closeProvenGaps(between: entries, &txn)
        if let newest = entries.last?.position {
            try closeTrailingGaps(after: newest, &txn)
        }
        try coalesceTouchedGaps(&txn)
        // The skeleton may have left a gap above its single event. An overlapping bootstrap chunk can
        // extend that run all the way to creation without ever calling recordLiveEndBreak. Only the gap
        // at the very start, immediately followed by this create event, has been proved empty.
        if let creation = entries.first, creation.event.isRoomCreate,
            let first = try slots.first(of: main, txn), let gap = first.gap,
            try slots.item(after: first.order, in: main, txn)?.event == creation.nid
        {
            try replace(gap, with: .roomStart, &txn)
        }
        let after = try liveEndAfterMerge(entries, main: main, edges: edges, txn)
        try slots.updateLive(after, gapSeqStep: closed ? 0 : 1, &txn)
        liveEnd = closed ? .continued(after) : .broken(after)
    }

    /// The batch with each event of main it repeats out of order moved ahead of the unknown run it follows (DC 7.3
    /// step 2, "a repeated event anchors nothing before it"; the `hostile` profile of PLAN W13.1's sweep).
    ///
    /// A run of unknown events goes right before its newer known neighbour, which is right when that neighbour has a
    /// gap before it (the run fills it) or nothing at all. An event of main that already follows an event or a
    /// boundary there leaves no room: the stream delivered it earlier, so the server repeats it, and placing the run
    /// before it would put events delivered now below the horizon of every room and out of the live end for good. Such
    /// an entry is moved ahead of the run when it follows the run's older known neighbour directly in main, so the run
    /// goes right after it and the two known events stay as adjacent as main holds them; any other repeat is left out,
    /// and the run goes after its older neighbour, or at the site when it has none. A repeat never counts as the
    /// batch's overlap with main on its own: a limited batch that only repeats an old event still records its gap. So a repeat never pulls new events below
    /// main's newest item (a bootstrap chunk that repeats the room's older events, carries new ones and repeats the
    /// newest stored event at its end would otherwise place the new ones between the two). Only events in main before
    /// the merge are judged; an island event the batch names is spliced at the live end first, so a run before it stays before it
    /// (the permalink race of DC 7.3 step 3).
    ///
    /// A run whose every event the server withheld while the account ignored its sender (`UnignoredSenders`: a user no
    /// longer ignored, an event no newer than the response that said so) is not news of the stream: the server left it
    /// out of the stream and out of every page while the sender was ignored, and a snapshot or a sync computed after the
    /// unignore carries it among the events the stream did deliver. The repeated event then anchors it as any known
    /// neighbour does, so it goes right before that event, in the server's order (the Unblock answered by a late
    /// bootstrap chunk, 2026-11-15); moved after it, the person's messages from the block would sit below newer ones at
    /// the end of the conversation for good, since a placed event never moves.
    private func withRepeatedAnchorsAhead(_ entries: [BatchEntry], _ txn: borrowing WriteTransaction) throws(StoreFailure) -> [BatchEntry] {
        var kept: [BatchEntry] = []
        for entry in entries {
            guard case .unknown = kept.last?.origin, let position = entry.position, case .main = position.role,
                let previous = try slots.item(before: position.order, in: position.sequence, txn), previous.gap == nil
            else {
                kept.append(entry)
                continue
            }
            let runStart = kept.lastIndex { $0.origin != .unknown }.map { kept.index(after: $0) } ?? kept.startIndex
            guard try !Self.withheldWhileIgnored(kept[runStart...], txn) else {
                kept.append(entry)
                continue
            }
            let older = kept[..<runStart].last?.position
            guard let neighbour = older, neighbour.sequence == position.sequence, neighbour.order == previous.order else {
                continue
            }
            kept.insert(entry, at: runStart)
        }
        return kept
    }

    /// Whether the server withheld every event of `run` from the account while it ignored the event's sender
    /// (`UnignoredSenders.withheld`); false for an empty run. The table holds a row only for a user unignored since, so
    /// the check costs one lookup per event of a run the rule above would otherwise move.
    private static func withheldWhileIgnored(_ run: ArraySlice<BatchEntry>, _ txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard !run.isEmpty else {
            return false
        }
        for entry in run {
            guard case .interned(let sender) = try txn.lookup(entry.event.sender),
                try UnignoredSenders.withheld(sender: sender, sentAt: entry.event.originTimestamp, in: txn)
            else {
                return false
            }
        }
        return true
    }

    /// The room's main sequence, created with the room's membership epoch when the room has none yet.
    mutating func mainSequence(_ txn: inout WriteTransaction) throws(StoreFailure) -> SequenceID {
        if let main = try slots.mainSequence(txn) {
            return main
        }
        return try slots.createSequence(.main, membershipEpoch: meta.membershipEpoch, &txn)
    }

    /// Splices every island holding a known event of the batch after main's last item, in the order the
    /// batch first names them, and returns the first item each brought (DC 7.3 step 3).
    private mutating func spliceIslands(
        of entries: [BatchEntry], after previousLast: SlotItem?, into main: SequenceID, _ txn: inout WriteTransaction
    ) throws(StoreFailure) -> [SlotItem] {
        var firstItems: [SlotItem] = []
        for island in Self.islands(holding: entries) {
            let insertion = Insertion(
                sequence: main, role: .main, lower: try spliceBound(main, txn), upper: .open, packing: .againstLower)
            if let first = try fold(island, into: main, role: .main, at: insertion, &txn).first {
                firstItems.append(first)
            }
        }
        return firstItems
    }

    /// The lower bound of a splice: the gap reserve above main's last item, so a live-end gap fits in front of
    /// the island's oldest item.
    private func spliceBound(_ main: SequenceID, _ txn: borrowing WriteTransaction) throws(StoreFailure) -> KeyBound {
        switch try slots.last(of: main, txn) {
        case .some(let last): .key(Self.reserved(after: last.order))
        case .none: .open
        }
    }

    /// Records the break of an unproven batch (DC 7.3 step 4, row `liveEnd`).
    ///
    /// A spliced island's older gap becomes the live-end gap (it already sits next to the island's oldest
    /// event with the island's own backward token); a spliced island that starts with a boundary already
    /// bounds the history before it, so nothing more is recorded. Otherwise a gap goes after main's previous last item with
    /// `backward_token = prev_batch` and `forward_token = since` when the room was continuous; without
    /// `prev_batch` nothing more is needed behind an existing gap, a continuous room gets a gap with only the
    /// forward token, and any other room gets a `roomStart` boundary when the batch starts with the room's
    /// creation, else `visibilityLimit`. A main that holds nothing yet and a batch that starts with the room's
    /// creation get the `roomStart` boundary even with a `prev_batch` (tuwunel sends one): nothing is older than
    /// a room's creation, and a gap there would only send a reader at the start to fetch an empty page.
    private mutating func recordLiveEndBreak(
        after previousLast: SlotItem?, splicedFirst: SlotItem?, batch: ServerOrderedBatch, edges: SyncTimelineEdges,
        main: SequenceID, _ txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let cause = Self.liveGapCause(edges, eventCount: batch.events.count)
        let forward = try continuousForwardToken(edges)
        if let islandGap = splicedFirst?.gap {
            let record = try slots.gap(islandGap, txn)
            let tokens = GapTokens(backward: record.tokens.backward, forward: forward ?? record.tokens.forward)
            try slots.update(record.rewritten(tokens: tokens, cause: cause), &txn)
            touch(islandGap)
        } else if case .boundary = splicedFirst?.content {
            return
        } else if previousLast == nil, batch.events.first?.isRoomCreate == true {
            try recordBoundary(.roomStart, after: nil, in: main, &txn)
        } else if let prevBatch = edges.prevBatch {
            try recordGap(
                after: previousLast, in: main, role: .main, tokens: GapTokens(backward: prevBatch, forward: forward), cause: cause,
                spacing: .adjacent, &txn)
        } else if previousLast?.gap != nil || batch.events.isEmpty {
            return
        } else if let forward {
            try recordGap(
                after: previousLast, in: main, role: .main, tokens: GapTokens(backward: nil, forward: forward), cause: cause,
                spacing: .adjacent, &txn)
        } else {
            let boundary: TimelineBoundary = batch.events.first?.isRoomCreate == true ? .roomStart : .visibilityLimit
            try recordBoundary(boundary, after: previousLast, in: main, &txn)
        }
    }

    /// `since` as the forward token of a live-end gap when the room's live end was continuous in this epoch.
    private func continuousForwardToken(_ edges: SyncTimelineEdges) throws(StoreFailure) -> PaginationToken? {
        guard case .continuous(let epoch) = meta.liveEnd, epoch == edges.epoch, let since = edges.since else {
            return nil
        }
        do {
            return try PaginationToken(since.rawValue)
        } catch {
            throw TimelineSlots.invariant("sync token is not a pagination token")
        }
    }

    /// `limitedSync`, or `suspectedSkip` when the flag said "not limited" but the batch filled the limit (C21).
    private static func liveGapCause(_ edges: SyncTimelineEdges, eventCount: Int) -> GapCause {
        switch edges.limited {
        case .limited: .limitedSync
        case .notLimited, .absent: eventCount >= edges.requestedLimit.count ? .suspectedSkip : .limitedSync
        }
    }

    /// The live end after the merge: sealed when spliced island events newer than the batch's newest event
    /// remain after it (the next batch must overlap them), else continuous in the request's epoch.
    private func liveEndAfterMerge(_ entries: [BatchEntry], main: SequenceID, edges: SyncTimelineEdges, _ txn: borrowing WriteTransaction)
        throws(StoreFailure) -> RoomLiveEnd
    {
        guard let newest = entries.last else {
            return .continuous(epoch: edges.epoch)
        }
        return try slots.newestEvent(of: main, txn)?.event == newest.nid ? .continuous(epoch: edges.epoch) : .sealed
    }

    /// The islands holding known events of the batch, in the order the batch first names them.
    private static func islands(holding entries: [BatchEntry]) -> [SequenceID] {
        entries.reduce(into: [SequenceID]()) { islands, entry in
            guard let position = entry.position, case .island = position.role, !islands.contains(position.sequence) else {
                return
            }
            islands.append(position.sequence)
        }
    }
}
