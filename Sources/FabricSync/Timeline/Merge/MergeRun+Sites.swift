internal import FabricCore
internal import FabricStore

/// The gap and island sites of a merge, and the folding of sequences they share (DC 7.3 steps 3 and 4).
extension MergeRun {
    /// Merges a `/messages` page into its gap (DC 7.3, rows `gap(G, .backward)` and `gap(G, .forward)`).
    ///
    /// The page is contiguous with the gap's side it was fetched from: a backward page ends right before the
    /// item that followed the gap, a forward page starts right after the item that preceded it. The gap closes
    /// when the page overlaps the run on its other side (the gap then lies between two events of the page or
    /// between the page and that item), or when the request was `to`-bounded and `end` is absent; otherwise it
    /// takes `end` as its token, or becomes a boundary when a backward page without `to` reached the start. A
    /// backward page that placed the room's `m.room.create` right after the gap reached the start too, with or
    /// without `end`: nothing is older than a room's creation, and servers give an `end` with the page that holds
    /// it, which would otherwise leave a gap above the creation for one more request to find empty.
    mutating func mergeIntoGap(_ resolved: [BatchEntry], site: GapSite, _ txn: inout WriteTransaction) throws(StoreFailure) {
        let neighbour: SlotItem? =
            switch site.direction {
            case .backward: try slots.item(after: site.position.order, in: site.position.sequence, txn)
            case .forward: try slots.item(before: site.position.order, in: site.position.sequence, txn)
            }
        try foldIntoTarget(resolved, site: FoldSite(gap: site.gap, position: site.position, direction: site.direction), &txn)
        var entries = try refreshed(resolved, txn)
        entries = try placeUnknownRuns(entries, site: .besideGap(site.gap, site.direction), &txn)
        try closeProvenGaps(between: entries, &txn)
        try closeGapsAtSite(entries, neighbour: neighbour, direction: site.direction, &txn)
        if let gap = try slots.position(ofGap: site.gap, txn) {
            if Self.overlapsFarSide(entries, of: gap, direction: site.direction) {
                try close(site.gap, &txn)
            } else if try !startsRoom(entries, after: site, &txn) {
                try settle(site, &txn)
            }
        }
        try coalesceTouchedGaps(&txn)
    }

    /// Merges a `/context` result (DC 7.3, 7.5): a new island bounded on both sides, unless the result
    /// overlaps stored events, in which case it joins their sequence and every sequence it overlaps folds
    /// into one (main when main is among them).
    mutating func mergeAsIsland(
        _ resolved: [BatchEntry], batch: ServerOrderedBatch, edges: ContextEdges, _ txn: inout WriteTransaction
    ) throws(StoreFailure) {
        guard !resolved.isEmpty else {
            return
        }
        guard resolved.contains(where: { $0.position != nil }) else {
            try createIsland(resolved, batch: batch, edges: edges, &txn)
            return
        }
        try foldIntoTarget(resolved, site: nil, &txn)
        let entries = try placeUnknownRuns(try refreshed(resolved, txn), site: .knownEventsOnly, &txn)
        try closeProvenGaps(between: entries, &txn)
        try coalesceTouchedGaps(&txn)
    }

    /// Deletes the gaps between consecutive events of the batch: the server put nothing between them. Entries
    /// placed by one run are adjacent by construction and are not checked.
    mutating func closeProvenGaps(between entries: [BatchEntry], _ txn: inout WriteTransaction) throws(StoreFailure) {
        for (older, newer) in zip(entries, entries.dropFirst()) {
            guard let olderPosition = older.position, let newerPosition = newer.position else {
                continue
            }
            switch (older.origin, newer.origin) {
            case (.run(let olderRun), .run(let newerRun)) where olderRun == newerRun:
                continue
            case (.run, _), (.known, _), (.unknown, _):
                try closeGaps(between: olderPosition, and: newerPosition, &txn)
            }
        }
    }

    /// Folds every sequence holding a known event of the batch, and the site gap's sequence, into one target:
    /// main when main is among them, else the site's sequence, else the first island the batch names (DC 7.3
    /// step 3).
    ///
    /// Each other sequence moves as one block next to the target event that the batch puts beside it: after
    /// the newest target event older than its own events, else before the oldest target event newer than
    /// them. An island the batch knows nothing of is the site gap's own island: a backward page ends right
    /// before its events, so it goes after the batch's newest target event; a forward page starts right after
    /// them, so it goes before the oldest. An island that the batch relates to no target event goes at the
    /// site (right after the gap for a backward page, right before it for a forward one).
    private mutating func foldIntoTarget(_ entries: [BatchEntry], site: FoldSite?, _ txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let sequences = (site.map { [$0.position] } ?? []) + entries.compactMap(\.position)
        let main = sequences.first { position in
            switch position.role {
            case .main: true
            case .island: false
            }
        }
        guard let target = main ?? sequences.first else {
            return
        }
        var folded: [SequenceID] = [target.sequence]
        for position in sequences where !folded.contains(position.sequence) {
            folded.append(position.sequence)
            let current = try refreshed(entries, txn)
            guard let insertion = try foldInsertion(of: position.sequence, into: target, entries: current, site: site, txn) else {
                continue
            }
            try fold(position.sequence, into: target.sequence, role: target.role, at: insertion, &txn)
        }
    }

    /// Where the block of `island` goes in `target`.
    private func foldInsertion(
        of island: SequenceID, into target: SlotPosition, entries: [BatchEntry], site: FoldSite?, _ txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> Insertion? {
        let own = entries.indices.filter { entries[$0].position?.sequence == island }
        let anchors = entries.indices.filter { entries[$0].position?.sequence == target.sequence }
        let older = own.first.flatMap { first in anchors.last { $0 < first } }.flatMap { entries[$0].position }
        let newer = own.last.flatMap { last in anchors.first { $0 > last } }.flatMap { entries[$0].position }
        switch (own.isEmpty, older, newer, site) {
        case (false, .some(let older), _, _):
            return try insertion(after: older, txn)
        case (false, .none, .some(let newer), _):
            return try insertion(before: newer, txn)
        case (true, _, _, .some(let site)):
            let edge: SlotPosition? =
                switch site.direction {
                case .backward: anchors.last.flatMap { entries[$0].position }
                case .forward: anchors.first.flatMap { entries[$0].position }
                }
            guard let edge else {
                return nil
            }
            return switch site.direction {
            case .backward: try insertion(after: edge, txn)
            case .forward: try insertion(before: edge, txn)
            }
        case (false, .none, .none, .some(let site)):
            guard let gap = try slots.position(ofGap: site.gap, txn), gap.sequence == target.sequence else {
                return nil
            }
            return switch site.direction {
            case .backward: try insertion(afterGap: gap, txn)
            case .forward: try insertion(before: gap, txn)
            }
        case (false, .none, .none, .none):
            guard let newest = anchors.last.flatMap({ entries[$0].position }) else {
                return nil
            }
            return try insertion(after: newest, txn)
        case (true, _, _, .none):
            return nil
        }
    }

    /// Whether the page holds an event of the run on the gap's far side (older than the gap for a backward
    /// page, newer for a forward one): the page then spans the gap, which is closed (DC 7.3 step 4).
    private static func overlapsFarSide(_ entries: [BatchEntry], of gap: SlotPosition, direction: PaginationDirection) -> Bool {
        entries.contains { entry in
            guard let position = entry.position, position.sequence == gap.sequence else {
                return false
            }
            return switch direction {
            case .backward: position.order < gap.order
            case .forward: gap.order < position.order
            }
        }
    }

    /// Deletes the gaps between the batch and the site's neighbour, which the page proved adjacent: after the
    /// batch's newest event for a backward page, before its oldest for a forward page.
    private mutating func closeGapsAtSite(
        _ entries: [BatchEntry], neighbour: SlotItem?, direction: PaginationDirection, _ txn: inout WriteTransaction
    ) throws(StoreFailure) {
        guard let neighbourEvent = neighbour?.event, let neighbourPosition = try slots.position(ofEvent: neighbourEvent, txn) else {
            return
        }
        switch direction {
        case .backward:
            if let newest = entries.last?.position {
                try closeGaps(between: newest, and: neighbourPosition, &txn)
            }
        case .forward:
            if let oldest = entries.first?.position {
                try closeGaps(between: neighbourPosition, and: oldest, &txn)
            }
        }
    }

    /// Replaces a backward page's site gap with the room's start when the item right after it is the page's
    /// `m.room.create` and nothing lies before it; answers whether it did.
    private mutating func startsRoom(_ entries: [BatchEntry], after site: GapSite, _ txn: inout WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .backward = site.direction, let create = entries.first(where: \.event.isRoomCreate),
            let position = try slots.position(ofGap: site.gap, txn),
            case .event(let next)? = try slots.item(after: position.order, in: position.sequence, txn)?.content, next == create.nid,
            try slots.item(before: position.order, in: position.sequence, txn) == nil
        else {
            return false
        }
        try replace(site.gap, with: .roomStart, &txn)
        return true
    }

    /// Closes or keeps a site gap that survived its page (DC 7.3 step 4).
    private mutating func settle(_ site: GapSite, _ txn: inout WriteTransaction) throws(StoreFailure) {
        let record = try slots.gap(site.gap, txn)
        switch (site.direction, site.page.end, site.page.bound) {
        case (_, .none, .toBounded):
            try closeGapsBeside(site.gap, toward: site.direction, &txn)
            try close(site.gap, &txn)
        case (.backward, .some(let end), _):
            try slots.update(record.rewritten(tokens: GapTokens(backward: end, forward: record.tokens.forward), cause: record.cause), &txn)
            touch(site.gap)
        case (.forward, .some(let end), _):
            try slots.update(record.rewritten(tokens: GapTokens(backward: record.tokens.backward, forward: end), cause: record.cause), &txn)
            touch(site.gap)
        case (.backward, .none, .unbounded):
            try closeGapsBeside(site.gap, toward: .backward, &txn)
            guard let position = try slots.position(ofGap: site.gap, txn) else {
                return
            }
            let older = try slots.item(before: position.order, in: position.sequence, txn)
            try replace(site.gap, with: older == nil ? .roomStart : .visibilityLimit, &txn)
        case (.forward, .none, .unbounded):
            guard let position = try slots.position(ofGap: site.gap, txn), case .main = position.role,
                try slots.item(after: position.order, in: position.sequence, txn) == nil
            else {
                return
            }
            try closeGapsBeside(site.gap, toward: .forward, &txn)
            try close(site.gap, &txn)
        }
    }

    /// Closes the gaps right beside the site gap on the page's side (after it for a backward page, before it
    /// for a forward one): a folded island's edge gap there lies in the same unknown stretch, which the page
    /// has just proven empty.
    private mutating func closeGapsBeside(_ gap: GapID, toward direction: PaginationDirection, _ txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        guard let position = try slots.position(ofGap: gap, txn) else {
            return
        }
        var beside: [GapID] = []
        var cursor = position.order
        while let item = try neighbour(of: cursor, in: position.sequence, toward: direction, txn), let next = item.gap {
            beside.append(next)
            cursor = item.order
        }
        for other in beside {
            try close(other, &txn)
        }
    }

    /// The item next to `order` on the page's side.
    private func neighbour(of order: OrderKey, in sequence: SequenceID, toward direction: PaginationDirection, _ txn: borrowing WriteTransaction)
        throws(StoreFailure) -> SlotItem?
    {
        switch direction {
        case .backward: try slots.item(after: order, in: sequence, txn)
        case .forward: try slots.item(before: order, in: sequence, txn)
        }
    }

    /// A new island `[older edge, events..., newer gap]`: the older edge is a gap with `start`, or without
    /// `start` a boundary; the newer gap carries `end` and is left out without one.
    private mutating func createIsland(
        _ entries: [BatchEntry], batch: ServerOrderedBatch, edges: ContextEdges, _ txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let island = try slots.createSequence(.island, membershipEpoch: meta.membershipEpoch, &txn)
        if let start = edges.start {
            try recordGap(
                after: nil, in: island, role: .island, tokens: GapTokens(backward: start, forward: nil), cause: .islandEdge,
                spacing: .adjacent, &txn)
        } else {
            try recordBoundary(batch.events.first?.isRoomCreate == true ? .roomStart : .visibilityLimit, after: nil, in: island, &txn)
        }
        let placed = try placeUnknownRuns(entries, site: .endOf(island, .island), &txn)
        guard let end = edges.end, let newestEntry = placed.last, let newest = newestEntry.position else {
            return
        }
        let last = SlotItem(sequence: island, order: newest.order, content: .event(newestEntry.nid))
        try recordGap(
            after: last, in: island, role: .island, tokens: GapTokens(backward: nil, forward: end), cause: .islandEdge,
            spacing: .reserved, &txn)
    }
}

/// The gap site of a page, as the fold of its sequences sees it.
struct FoldSite {
    /// The site gap.
    let gap: GapID
    /// Its position before the merge.
    let position: SlotPosition
    /// The page's direction.
    let direction: PaginationDirection
}
