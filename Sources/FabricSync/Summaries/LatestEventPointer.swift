internal import FabricStore

/// The maintained latest-event pointer of DC 10.3 (attack R1-P5).
///
/// A newly placed or changed event replaces the pointer only when it is a candidate newer than the pointer:
/// O(1) per changed event, and a hidden or state event never triggers a scan. Only when the pointed event stops
/// qualifying (redacted, edited into a hidden form, decrypted to a hidden type, moved out of the main sequence)
/// does the pointer scan backwards from it, at most `limits.scanBound` items; if none qualifies within the bound the
/// room shows no latest item and `LatestEventScanJob` continues the scan in chunks below the last item read.
/// While such a scan is unfinished a changed candidate replaces the pointer only when it lies above the last
/// item read: one further back could hide a newer candidate nobody has read, which the job then finds.
/// An outgoing message, media item, sticker, poll or location always follows every placed event, so the newest
/// one is the latest item while it exists.
///
/// `select` is the full computation the rebuild and the audit use: the same candidacy formula, scanning the
/// whole main sequence in chunks; it equals the incremental pointer once every scan mark is drained.
struct LatestEventPointer {
    /// The candidacy and outgoing reads.
    let reading: LatestEventReading
    /// The bounds of the scans.
    let limits: LatestEventLimits

    /// The pointer after a commit that changed `changes` in `room`, starting from the stored `old`.
    ///
    /// Only the newest changed candidate can move the pointer, so it is found once and compared with what the
    /// stored pointer leads to; when it is newer than the pointed event itself, the pointed event is not even
    /// read, since everything the pointer could lead to lies at or below it. The preview is built only for the
    /// candidate shown.
    func next<Store: SummaryReading & ~Copyable>(
        old: LatestItem, room: RoomNid, changes: inout ChangedCandidates, in store: borrowing Store
    ) throws(StoreFailure) -> LatestResolution {
        if let outgoing = try reading.newestOutgoing(in: room, in: store) {
            return LatestResolution(item: .outgoing(outgoing.transaction), preview: outgoing.preview, scan: .complete)
        }
        guard let main = changes.main else {
            return LatestResolution(item: .none, preview: .none, scan: .complete)
        }
        let changed = try changes.newest(in: store)
        let pointed = try pointedSlot(old, main: main, in: store)
        if let changed, let pointed, changed.order > pointed.order {
            return try shown(changed, in: store)
        }
        switch try fromPointer(pointed, main: main, in: store) {
        case .found(let found):
            return try shown(changed.flatMap { $0.order > found.order ? $0 : nil } ?? found, in: store)
        case .reachedStart:
            return try resolution(newest: changed, otherwise: .complete, in: store)
        case .stopped(let last):
            // Items below `last` were never read, so a changed candidate there may hide a newer unread one.
            return try resolution(newest: changed.flatMap { $0.order > last ? $0 : nil }, otherwise: .continueBelow(last), in: store)
        }
    }

    /// The pointer at `candidate`, with its preview.
    func shown<Store: SummaryReading & ~Copyable>(_ candidate: QualifiedCandidate, in store: borrowing Store) throws(StoreFailure)
        -> LatestResolution
    {
        let preview = try reading.preview(of: candidate.event, from: candidate.basis, in: store)
        return LatestResolution(item: .event(candidate.event), preview: preview, scan: .complete)
    }

    /// The pointer at `newest` when a changed event qualifies, else no latest item with `scan` left to do.
    private func resolution<Store: SummaryReading & ~Copyable>(
        newest: QualifiedCandidate?, otherwise scan: ScanState, in store: borrowing Store
    ) throws(StoreFailure) -> LatestResolution {
        guard let newest else {
            return LatestResolution(item: .none, preview: .none, scan: scan)
        }
        return try shown(newest, in: store)
    }

    /// The slot of the stored pointer's event when it is placed in `main`.
    private func pointedSlot<Store: SummaryReading & ~Copyable>(_ old: LatestItem, main: SequenceID, in store: borrowing Store)
        throws(StoreFailure) -> PointedSlot?
    {
        guard case .event(let pointer) = old, let slot = try store.query(EventSlotQuery.ofEvent, pointer).first, slot.sequence == main
        else {
            return nil
        }
        return PointedSlot(event: pointer, order: slot.order)
    }

    /// The candidate the stored pointer leads to: the pointed event while it still qualifies, else the first
    /// candidate of a bounded scan below it (below the newest item when there is no placed pointer).
    private func fromPointer<Store: SummaryReading & ~Copyable>(_ pointed: PointedSlot?, main: SequenceID, in store: borrowing Store)
        throws(StoreFailure) -> BoundedScan
    {
        guard let pointed else {
            return try boundedScan(main, below: nil, limit: limits.scanBound, in: store)
        }
        guard case .candidate(let basis) = try reading.qualification(of: pointed.event, in: store) else {
            return try boundedScan(main, below: pointed.order, limit: limits.scanBound, in: store)
        }
        return .found(QualifiedCandidate(event: pointed.event, order: pointed.order, basis: basis))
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
            switch try boundedScan(main, below: below, limit: limits.fullScanChunk, in: store) {
            case .found(let found):
                return try shown(found, in: store)
            case .reachedStart:
                return LatestResolution(item: .none, preview: .none, scan: .complete)
            case .stopped(let last):
                below = last
            }
        }
    }

    /// Reads at most `limit` items of `sequence` before `below` (from the newest item when nil), newest first,
    /// and returns the first candidate, without its preview.
    func boundedScan<Store: SummaryReading & ~Copyable>(
        _ sequence: SequenceID, below: OrderKey?, limit: Int, in store: borrowing Store
    ) throws(StoreFailure) -> BoundedScan {
        let items =
            switch below {
            case .some(let key): try store.query(ItemsBelowQuery.newestFirst, Parameters(sequence, key, Int64(limit)))
            case .none: try store.query(NewestItemsQuery.newestFirst, Parameters(sequence, Int64(limit)))
            }
        for item in items {
            guard let event = item.event, case .candidate(let basis) = try reading.qualification(of: event, in: store) else {
                continue
            }
            return .found(QualifiedCandidate(event: event, order: item.order, basis: basis))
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
enum BoundedScan {
    /// A candidate.
    case found(QualifiedCandidate)
    /// No candidate, and nothing older remains.
    case reachedStart
    /// No candidate among the items read; older items remain below this key.
    case stopped(OrderKey)
}

/// The stored pointer's event and where it is placed.
private struct PointedSlot {
    /// The event.
    let event: EventNid
    /// Its key.
    let order: OrderKey
}

/// The bounds of the latest-event scans (DC 10.3, CR-W13-37): an incremental scan reads at most `scanBound` items below
/// the pointer, and a full scan (the rebuild, the audit, `LatestEventScanJob`) reads `fullScanChunk` items at a time.
///
/// Production uses `standard`, DC 10.3's 200 and 500. A test lowers them so that a handful of items reach the bound and
/// the job's chunks; the initialiser refuses a bound below one item.
///
/// ```swift
/// let summary = RoomSummary(ownUser: me, plaintext: plaintext, previewWords: words, limits: .standard)
/// let small = try LatestEventLimits(scanBound: 4, fullScanChunk: 3)
/// ```
package struct LatestEventLimits: Sendable, Hashable {
    /// The most items one incremental scan reads.
    package let scanBound: Int
    /// The items one chunk of a full scan reads.
    package let fullScanChunk: Int

    /// DC 10.3's bounds: 200 items per incremental scan, 500 per full-scan chunk.
    package static let standard = LatestEventLimits(validatedScanBound: 200, fullScanChunk: 500)

    /// Limits of `scanBound` and `fullScanChunk` items, both positive.
    package init(scanBound: Int, fullScanChunk: Int) throws(LatestEventLimitsError) {
        guard scanBound > 0, fullScanChunk > 0 else {
            throw .notPositive
        }
        self.init(validatedScanBound: scanBound, fullScanChunk: fullScanChunk)
    }

    /// Limits known to be positive.
    private init(validatedScanBound scanBound: Int, fullScanChunk: Int) {
        self.scanBound = scanBound
        self.fullScanChunk = fullScanChunk
    }
}

/// Why latest-event limits were refused.
package enum LatestEventLimitsError: Error, Sendable, Equatable {
    /// A bound was zero or negative.
    case notPositive
}
