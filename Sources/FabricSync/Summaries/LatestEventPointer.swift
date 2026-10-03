internal import FabricStore

/// The maintained latest-event pointer of DC 10.3 (attack R1-P5).
///
/// A newly placed or changed event replaces the pointer only when it is a candidate newer than the pointer:
/// O(1) per changed event, and a hidden or state event never triggers a scan. Only when the pointed event stops
/// qualifying (redacted, edited into a hidden form, decrypted to a hidden type, moved out of the main sequence)
/// does the pointer scan backwards from it, at most `scanBound` items; if none qualifies within the bound the
/// room shows no latest item and `LatestEventScanJob` continues the scan in chunks below the last item read.
/// An outgoing message, media item, sticker, poll or location always follows every placed event, so the newest
/// one is the latest item while it exists.
///
/// `select` is the full computation the rebuild and the audit use: the same candidacy formula, scanning the
/// whole main sequence in chunks; it equals the incremental pointer once every scan mark is drained.
struct LatestEventPointer {
    /// The most items one incremental scan reads (DC 10.3).
    static let scanBound = 200
    /// The items one chunk of a full scan reads.
    static let fullScanChunk = 500

    /// The candidacy and outgoing reads.
    let reading: LatestEventReading

    /// The pointer after a commit that changed `changed` events of `room`, starting from the stored `old`.
    func next<Store: SummaryReading & ~Copyable>(
        old: LatestItem, room: RoomNid, changed: [EventNid], in store: borrowing Store
    ) throws(StoreFailure) -> LatestResolution {
        if let outgoing = try reading.newestOutgoing(in: room, in: store) {
            return LatestResolution(item: .outgoing(outgoing.transaction), preview: outgoing.preview, scan: .complete)
        }
        guard let main = try store.query(MainSequenceQuery.ofRoom, room).first?.sequence else {
            return LatestResolution(item: .none, preview: .none, scan: .complete)
        }
        let fromPointer = try fromPointer(old, main: main, in: store)
        let base: FoundCandidate? =
            switch fromPointer {
            case .found(let found): found
            case .reachedStart, .stopped: nil
            }
        if let newest = try newestCandidate(among: changed, in: main, above: base?.order, in: store) ?? base {
            return LatestResolution(item: .event(newest.event), preview: newest.preview, scan: .complete)
        }
        let scan: ScanState =
            switch fromPointer {
            case .stopped(let last): .continueBelow(last)
            case .found, .reachedStart: .complete
            }
        return LatestResolution(item: .none, preview: .none, scan: scan)
    }

    /// The candidate the stored pointer leads to: the pointed event while it still qualifies, else the first
    /// candidate of a bounded scan below it (below the newest item when there is no placed pointer).
    private func fromPointer<Store: SummaryReading & ~Copyable>(_ old: LatestItem, main: SequenceID, in store: borrowing Store)
        throws(StoreFailure) -> BoundedScan
    {
        guard case .event(let pointer) = old, let slot = try store.query(EventSlotQuery.ofEvent, pointer).first, slot.sequence == main
        else {
            return try boundedScan(main, below: nil, limit: Self.scanBound, in: store)
        }
        guard case .candidate(let preview) = try reading.candidacy(of: pointer, in: store) else {
            return try boundedScan(main, below: slot.order, limit: Self.scanBound, in: store)
        }
        return .found(FoundCandidate(event: pointer, order: slot.order, preview: preview))
    }

    /// The newest candidate among `events` placed in `main` above `bound` (any placed candidate without one).
    private func newestCandidate<Store: SummaryReading & ~Copyable>(
        among events: [EventNid], in main: SequenceID, above bound: OrderKey?, in store: borrowing Store
    ) throws(StoreFailure) -> FoundCandidate? {
        var candidates: [FoundCandidate] = []
        for event in events {
            guard let slot = try store.query(EventSlotQuery.ofEvent, event).first, slot.sequence == main,
                bound.map({ slot.order > $0 }) ?? true, case .candidate(let preview) = try reading.candidacy(of: event, in: store)
            else {
                continue
            }
            candidates.append(FoundCandidate(event: event, order: slot.order, preview: preview))
        }
        return candidates.max { $0.order < $1.order }
    }

    /// The latest item of `room` computed from primary data alone (rebuild, digest).
    func select<Store: SummaryReading & ~Copyable>(room: RoomNid, in store: borrowing Store) throws(StoreFailure) -> LatestResolution {
        if let outgoing = try reading.newestOutgoing(in: room, in: store) {
            return LatestResolution(item: .outgoing(outgoing.transaction), preview: outgoing.preview, scan: .complete)
        }
        guard let main = try store.query(MainSequenceQuery.ofRoom, room).first?.sequence else {
            return LatestResolution(item: .none, preview: .none, scan: .complete)
        }
        var below: OrderKey?
        while true {
            switch try boundedScan(main, below: below, limit: Self.fullScanChunk, in: store) {
            case .found(let found):
                return LatestResolution(item: .event(found.event), preview: found.preview, scan: .complete)
            case .reachedStart:
                return LatestResolution(item: .none, preview: .none, scan: .complete)
            case .stopped(let last):
                below = last
            }
        }
    }

    /// Reads at most `limit` items of `sequence` before `below` (from the newest item when nil), newest first,
    /// and returns the first candidate.
    func boundedScan<Store: SummaryReading & ~Copyable>(
        _ sequence: SequenceID, below: OrderKey?, limit: Int, in store: borrowing Store
    ) throws(StoreFailure) -> BoundedScan {
        let items =
            switch below {
            case .some(let key): try store.query(ItemsBelowQuery.newestFirst, Parameters(sequence, key, Int64(limit)))
            case .none: try store.query(NewestItemsQuery.newestFirst, Parameters(sequence, Int64(limit)))
            }
        for item in items {
            guard let event = item.event, case .candidate(let preview) = try reading.candidacy(of: event, in: store) else {
                continue
            }
            return .found(FoundCandidate(event: event, order: item.order, preview: preview))
        }
        guard items.count == limit, let last = items.last else {
            return .reachedStart
        }
        return .stopped(last.order)
    }
}

/// The latest item of a room with its preview and whether a scan must continue.
struct LatestResolution: Sendable, Equatable {
    /// The latest item.
    let item: LatestItem
    /// Its preview.
    let preview: SummaryPreview
    /// Whether the bounded scan ended before the sequence's start without a candidate.
    let scan: ScanState
}

/// Whether a bounded scan left work for `LatestEventScanJob`.
enum ScanState: Sendable, Equatable {
    /// Nothing is left to scan.
    case complete
    /// The scan stopped at this item; older items are unread.
    case continueBelow(OrderKey)
}

/// The outcome of one bounded scan.
enum BoundedScan: Sendable, Equatable {
    /// A candidate.
    case found(FoundCandidate)
    /// No candidate, and nothing older remains.
    case reachedStart
    /// No candidate among the items read; older items remain below this key.
    case stopped(OrderKey)
}

/// A candidate found in the main sequence.
struct FoundCandidate: Sendable, Equatable {
    /// The event.
    let event: EventNid
    /// Its key.
    let order: OrderKey
    /// Its preview.
    let preview: SummaryPreview
}
