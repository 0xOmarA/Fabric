internal import FabricCore
internal import FabricStore

/// Gap bookkeeping of a merge: recording, closing and coalescing gaps (DC 7.3 step 4).
extension MergeRun {
    /// Records a gap right after `previous` (or at the start of `sequence` when absent).
    ///
    /// A gap is never created beside an existing gap (DC 7.3, attack R3-INTEGRITY-04): the existing row keeps
    /// its ID, takes the new gap's token on the new gap's side and the newer cause. Otherwise a new row is
    /// inserted after `previous`: at the next major (`adjacent`, the live-end rule of DC 7.1), or past the gap
    /// reserve when nothing follows (`reserved`, so a forward fill into it still finds free majors).
    mutating func recordGap(
        after previous: SlotItem?, in sequence: SequenceID, role: SequenceRole, tokens: GapTokens, cause: GapCause,
        spacing: GapSpacing, _ txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let next: SlotItem? =
            switch previous {
            case .some(let previous): try slots.item(after: previous.order, in: sequence, txn)
            case .none: try slots.first(of: sequence, txn)
            }
        if let existing = previous?.gap {
            let record = try slots.gap(existing, txn)
            let merged = GapTokens(backward: tokens.backward ?? record.tokens.backward, forward: record.tokens.forward)
            try slots.update(record.rewritten(tokens: merged, cause: cause), &txn)
            touch(existing)
        } else if let existing = next?.gap {
            let record = try slots.gap(existing, txn)
            let merged = GapTokens(backward: record.tokens.backward, forward: tokens.forward ?? record.tokens.forward)
            try slots.update(record.rewritten(tokens: merged, cause: cause), &txn)
            touch(existing)
        } else {
            let gap = try slots.insertGap(in: sequence, tokens: tokens, cause: cause, &txn)
            let lower: KeyBound =
                switch (previous, next, spacing) {
                case (.some(let previous), .none, .reserved): .key(Self.reserved(after: previous.order))
                case (.some(let previous), _, _): .key(previous.order)
                case (.none, _, _): .open
                }
            let order = try Self.keys(lower, next.map { .key($0.order) } ?? .open, count: 1, packing: .againstLower)
            guard let key = order.first else {
                throw TimelineSlots.invariant("order key allocation returned no key")
            }
            try slots.insert(SlotItem(sequence: sequence, order: key, content: .gap(gap)), event: nil, &txn)
            reportCreated(gap, order: key, role: role)
            touch(gap)
        }
    }

    /// Places a boundary right after `previous` (or at the start of `sequence`).
    mutating func recordBoundary(
        _ boundary: TimelineBoundary, after previous: SlotItem?, in sequence: SequenceID, _ txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let next: SlotItem? =
            switch previous {
            case .some(let previous): try slots.item(after: previous.order, in: sequence, txn)
            case .none: try slots.first(of: sequence, txn)
            }
        let order = try Self.keys(
            previous.map { .key($0.order) } ?? .open, next.map { .key($0.order) } ?? .open, count: 1, packing: .againstLower)
        guard let key = order.first else {
            throw TimelineSlots.invariant("order key allocation returned no key")
        }
        try slots.insert(SlotItem(sequence: sequence, order: key, content: .boundary(boundary)), event: nil, &txn)
        reportBoundary(boundary)
    }

    /// Deletes a gap the batch closed: its item and its row.
    mutating func close(_ gap: GapID, _ txn: inout WriteTransaction) throws(StoreFailure) {
        try removeGap(gap, &txn)
        reportClosed(gap)
    }

    /// Replaces a gap by a boundary at the same key (pagination reached the start of visible history).
    mutating func replace(_ gap: GapID, with boundary: TimelineBoundary, _ txn: inout WriteTransaction) throws(StoreFailure) {
        guard let position = try slots.position(ofGap: gap, txn) else {
            return
        }
        try removeGap(gap, &txn)
        try slots.insert(SlotItem(sequence: position.sequence, order: position.order, content: .boundary(boundary)), event: nil, &txn)
        reportClosed(gap)
        reportBoundary(boundary)
    }

    /// Deletes the gaps between two items when nothing but gaps lies between them: the batch proved the two
    /// items adjacent in the server's order.
    mutating func closeGaps(between older: SlotPosition, and newer: SlotPosition, _ txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        guard older.sequence == newer.sequence, older.order < newer.order else {
            return
        }
        var between: [GapID] = []
        var cursor = older.order
        while let item = try slots.item(after: cursor, in: older.sequence, txn), item.order < newer.order {
            guard let gap = item.gap else {
                return
            }
            between.append(gap)
            cursor = item.order
        }
        for gap in between {
            try close(gap, &txn)
        }
    }

    /// Deletes the gaps after `position` when only gaps follow it: the batch reaches the live end, after which
    /// nothing exists (DC 7.3 step 3, a spliced island's trailing gap).
    mutating func closeTrailingGaps(after position: SlotPosition, _ txn: inout WriteTransaction) throws(StoreFailure) {
        var trailing: [GapID] = []
        var cursor = position.order
        while let item = try slots.item(after: cursor, in: position.sequence, txn) {
            guard let gap = item.gap else {
                return
            }
            trailing.append(gap)
            cursor = item.order
        }
        for gap in trailing {
            try close(gap, &txn)
        }
    }

    /// Merges every touched gap with an adjacent gap: the older row survives under its ID, keeps the older
    /// side's forward token and takes the newer side's backward token (the tokens nearest the events on each
    /// side), the earlier creation commit and the newer cause (DC 7.3).
    mutating func coalesceTouchedGaps(_ txn: inout WriteTransaction) throws(StoreFailure) {
        var pending = takeTouchedGaps()
        while let gap = pending.popLast() {
            guard let position = try slots.position(ofGap: gap, txn) else {
                continue
            }
            if let older = try slots.item(before: position.order, in: position.sequence, txn)?.gap {
                try coalesce(older: older, newer: gap, &txn)
                pending.append(older)
            } else if let newer = try slots.item(after: position.order, in: position.sequence, txn)?.gap {
                try coalesce(older: gap, newer: newer, &txn)
                pending.append(gap)
            }
        }
    }

    /// Folds `newer` into `older`.
    private mutating func coalesce(older: GapID, newer: GapID, _ txn: inout WriteTransaction) throws(StoreFailure) {
        let survivor = try slots.gap(older, txn)
        let deleted = try slots.gap(newer, txn)
        let tokens = GapTokens(
            backward: deleted.tokens.backward ?? survivor.tokens.backward, forward: survivor.tokens.forward ?? deleted.tokens.forward)
        let merged = GapRecord(
            id: survivor.id, sequence: survivor.sequence, tokens: tokens, cause: deleted.cause, fill: survivor.fill,
            attempts: survivor.attempts, createdCommit: min(survivor.createdCommit, deleted.createdCommit))
        try removeGap(newer, &txn)
        try slots.update(merged, &txn)
        reportCoalesced(survivor: older, deleted: newer)
    }

    /// Deletes a gap's item and row.
    private mutating func removeGap(_ gap: GapID, _ txn: inout WriteTransaction) throws(StoreFailure) {
        if let position = try slots.position(ofGap: gap, txn) {
            try slots.deleteItem(at: position.order, in: position.sequence, &txn)
        }
        try slots.deleteGapRow(gap, &txn)
    }
}

/// Where a new gap goes after its older neighbour.
enum GapSpacing {
    /// At the next free major.
    case adjacent
    /// Past the gap reserve, when nothing follows.
    case reserved
}
