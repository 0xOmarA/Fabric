internal import FabricCore
internal import FabricStore

/// The state of one `TimelineMerge.apply`: the room's slots, what the merge has done so far, and the gaps it
/// touched, which are checked for adjacency at the end (DC 7.3 "gaps never sit next to each other").
struct MergeRun {
    /// The room's timeline tables.
    let slots: TimelineSlots
    /// The room's timeline columns of `room_meta` before the merge.
    let meta: RoomTimelineMeta
    /// The arrival recorded for events this merge stores.
    let arrival: Arrival
    /// Events that entered main.
    private(set) var placedInMain: [PlacedInMain] = []
    /// Events newly placed in an island.
    private(set) var placedInIslands: [EventNid] = []
    /// Gaps created or moved into main.
    private(set) var gapsPlaced: [PlacedGap] = []
    /// Gaps deleted by coalescing.
    private(set) var gapsCoalesced: [GapCoalescence] = []
    /// Gaps closed or replaced by a boundary.
    private(set) var gapsClosed: [GapID] = []
    /// Boundaries placed.
    private(set) var boundariesPlaced: [TimelineBoundary] = []
    /// The live end after a live-end merge.
    var liveEnd: LiveEndChange = .unchanged
    /// Gaps created, moved or rewritten; checked for adjacent gaps at the end.
    private var touchedGaps: [GapID] = []

    /// The majors a gap keeps free on a side that has room (DC 7.1: "gaps reserve 2^32").
    static let gapReserve: Int64 = 1 << 32

    /// A run over `slots`.
    init(slots: TimelineSlots, meta: RoomTimelineMeta, arrival: Arrival) {
        self.slots = slots
        self.meta = meta
        self.arrival = arrival
    }

    /// What the merge did.
    var report: MergeReport {
        MergeReport(
            placedInMain: placedInMain, placedInIslands: placedInIslands, gapsPlaced: gapsPlaced, gapsCoalesced: gapsCoalesced,
            gapsClosed: gapsClosed, boundariesPlaced: boundariesPlaced, liveEnd: liveEnd)
    }

    /// Interns the batch's events and finds where each is placed (step 1); an event not yet placed has its
    /// `event` row stored now. An event first received in another room is not this room's and is left out.
    mutating func resolve(_ events: [BatchEvent], _ txn: inout WriteTransaction) throws(StoreFailure) -> [BatchEntry] {
        var entries: [BatchEntry] = []
        for event in events {
            let reference = try txn.intern(event.id, receivedIn: slots.roomNid)
            guard reference.container == slots.roomNid else {
                continue
            }
            let position = try slots.position(ofEvent: reference.nid, txn)
            if position == nil {
                try slots.store(event, as: reference.nid, arrival: arrival, &txn)
            }
            entries.append(BatchEntry(event: event, nid: reference.nid, position: position, origin: position == nil ? .unknown : .known))
        }
        return entries
    }

    /// The entries with the current positions of their events (folding re-keys island events).
    func refreshed(_ entries: [BatchEntry], _ txn: borrowing WriteTransaction) throws(StoreFailure) -> [BatchEntry] {
        var result: [BatchEntry] = []
        for entry in entries {
            switch entry.position {
            case .some:
                result.append(entry.moved(to: try slots.position(ofEvent: entry.nid, txn)))
            case .none:
                result.append(entry)
            }
        }
        return result
    }

    /// Places every maximal run of unknown entries next to its known neighbour in the batch, or at `site`
    /// when the batch has no known event (step 2), and returns the entries with their positions.
    mutating func placeUnknownRuns(_ entries: [BatchEntry], site: RunSite, _ txn: inout WriteTransaction) throws(StoreFailure)
        -> [BatchEntry]
    {
        var result = entries
        for (runIndex, run) in Self.unknownRuns(in: entries).enumerated() {
            let insertion: Insertion =
                if let newer = result[run.upperBound...].first?.position {
                    try insertion(before: newer, txn)
                } else if let older = result[..<run.lowerBound].last?.position {
                    try insertion(after: older, txn)
                } else {
                    try insertion(at: site, txn)
                }
            let positions = try place(Array(result[run]), at: insertion, &txn)
            for (offset, position) in positions.enumerated() {
                let index = run.lowerBound + offset
                result[index] = BatchEntry(event: result[index].event, nid: result[index].nid, position: position, origin: .run(runIndex))
            }
        }
        return result
    }

    /// The insertion a site offers to a batch without known events.
    private func insertion(at site: RunSite, _ txn: borrowing WriteTransaction) throws(StoreFailure) -> Insertion {
        switch site {
        case .endOf(let sequence, let role):
            return try insertionAtEnd(of: sequence, role: role, txn)
        case .besideGap(let gap, let direction):
            guard let position = try slots.position(ofGap: gap, txn) else {
                throw TimelineSlots.invariant("site gap vanished during its merge")
            }
            return switch direction {
            case .backward: try insertion(afterGap: position, txn)
            case .forward: try insertion(before: position, txn)
            }
        case .knownEventsOnly:
            throw TimelineSlots.invariant("a batch expected to overlap holds no known event")
        }
    }

    /// Inserts `entries` in order at `insertion` and reports each placement.
    private mutating func place(_ entries: [BatchEntry], at insertion: Insertion, _ txn: inout WriteTransaction)
        throws(StoreFailure) -> [SlotPosition]
    {
        let keys = try Self.keys(insertion.lower, insertion.upper, count: entries.count, packing: insertion.packing)
        var positions: [SlotPosition] = []
        for (entry, key) in zip(entries, keys) {
            try slots.insert(SlotItem(sequence: insertion.sequence, order: key, content: .event(entry.nid)), event: entry.event.id, &txn)
            switch insertion.role {
            case .main: placedInMain.append(PlacedInMain(event: entry.nid, order: key, route: .inserted))
            case .island: placedInIslands.append(entry.nid)
            }
            positions.append(SlotPosition(sequence: insertion.sequence, role: insertion.role, order: key))
        }
        return positions
    }

    /// The insertion immediately before the item at `position`, packed against it.
    func insertion(before position: SlotPosition, _ txn: borrowing WriteTransaction) throws(StoreFailure) -> Insertion {
        let previous = try slots.item(before: position.order, in: position.sequence, txn)
        return Insertion(
            sequence: position.sequence, role: position.role, lower: previous.map { .key($0.order) } ?? .open,
            upper: .key(position.order), packing: .againstUpper)
    }

    /// The insertion immediately after the item at `position`, packed against it.
    func insertion(after position: SlotPosition, _ txn: borrowing WriteTransaction) throws(StoreFailure) -> Insertion {
        let next = try slots.item(after: position.order, in: position.sequence, txn)
        return Insertion(
            sequence: position.sequence, role: position.role, lower: .key(position.order),
            upper: next.map { .key($0.order) } ?? .open, packing: .againstLower)
    }

    /// The insertion immediately after the gap at `position`; when the gap ends its sequence, its reserve of
    /// majors is skipped so that later pages into it still find free majors (DC 7.1).
    func insertion(afterGap position: SlotPosition, _ txn: borrowing WriteTransaction) throws(StoreFailure) -> Insertion {
        let next = try slots.item(after: position.order, in: position.sequence, txn)
        return Insertion(
            sequence: position.sequence, role: position.role, lower: .key(next == nil ? Self.reserved(after: position.order) : position.order),
            upper: next.map { .key($0.order) } ?? .open, packing: .againstLower)
    }

    /// The insertion after the last item of a sequence (empty sequences start at major 0); after a gap the
    /// gap's reserve is skipped, so back-pagination into it finds free majors (DC 7.1).
    func insertionAtEnd(of sequence: SequenceID, role: SequenceRole, _ txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Insertion
    {
        let lower: KeyBound =
            switch try slots.last(of: sequence, txn) {
            case .none: .open
            case .some(let last) where last.gap != nil: .key(Self.reserved(after: last.order))
            case .some(let last): .key(last.order)
            }
        return Insertion(sequence: sequence, role: role, lower: lower, upper: .open, packing: .againstLower)
    }

    /// Moves every item of `island` into `target` at `insertion`, in order, removes the island (step 3), and
    /// returns the items at their new keys.
    ///
    /// Events moving into main are first placements in main and are reported; gaps keep their rows and IDs
    /// and change sequence. At an open end each gap keeps its reserve of majors on both sides.
    @discardableResult
    mutating func fold(
        _ island: SequenceID, into target: SequenceID, role: SequenceRole, at insertion: Insertion, _ txn: inout WriteTransaction
    ) throws(StoreFailure) -> [SlotItem] {
        let items = try slots.items(of: island, txn)
        let keys = try Self.foldKeys(for: items, at: insertion)
        for item in items {
            try slots.deleteItem(at: item.order, in: island, &txn)
        }
        var movedItems: [SlotItem] = []
        for (item, key) in zip(items, keys) {
            let moved = SlotItem(sequence: target, order: key, content: item.content)
            movedItems.append(moved)
            switch item.content {
            case .event(let nid):
                try slots.insert(moved, event: try eventID(of: nid, txn), &txn)
                if case .main = role {
                    placedInMain.append(PlacedInMain(event: nid, order: key, route: .foldedFromIsland))
                }
            case .gap(let gap):
                try slots.insert(moved, event: nil, &txn)
                let record = try slots.gap(gap, txn)
                try slots.update(record.moved(to: target), &txn)
                touch(gap)
                if case .main = role {
                    gapsPlaced.append(PlacedGap(gap: gap, order: key, role: .main, route: .foldedFromIsland))
                }
            case .boundary:
                try slots.insert(moved, event: nil, &txn)
            }
        }
        try slots.deleteSequence(island, &txn)
        try PageBoundaries.dropSequence(island, in: &txn)
        try closeGapBeforeBoundary(movedItems.first, &txn)
        return movedItems
    }

    /// Closes the gap right before a folded island that starts with a boundary: the island reached the start
    /// of visible history, so nothing can lie in a gap before it.
    private mutating func closeGapBeforeBoundary(_ first: SlotItem?, _ txn: inout WriteTransaction) throws(StoreFailure) {
        guard let first, case .boundary = first.content,
            let gap = try slots.item(before: first.order, in: first.sequence, txn)?.gap
        else {
            return
        }
        try close(gap, &txn)
    }

    /// Records a gap as touched, for the adjacency check.
    mutating func touch(_ gap: GapID) {
        touchedGaps.append(gap)
    }

    /// Takes the touched gaps, clearing the list.
    mutating func takeTouchedGaps() -> [GapID] {
        defer { touchedGaps = [] }
        return touchedGaps
    }

    /// Reports a created gap.
    mutating func reportCreated(_ gap: GapID, order: OrderKey, role: SequenceRole) {
        gapsPlaced.append(PlacedGap(gap: gap, order: order, role: role, route: .created))
    }

    /// Reports a closed gap.
    mutating func reportClosed(_ gap: GapID) {
        gapsClosed.append(gap)
    }

    /// Reports a coalescence.
    mutating func reportCoalesced(survivor: GapID, deleted: GapID) {
        gapsCoalesced.append(GapCoalescence(survivor: survivor, deleted: deleted))
    }

    /// Reports a placed boundary.
    mutating func reportBoundary(_ boundary: TimelineBoundary) {
        boundariesPlaced.append(boundary)
    }

    /// The event ID behind an interned integer, for marks.
    private func eventID(of nid: EventNid, _ txn: borrowing WriteTransaction) throws(StoreFailure) -> EventId {
        switch try txn.identifier(of: nid) {
        case .interned(let event): event
        case .notInterned: throw TimelineSlots.invariant("placed event \(nid) is not interned")
        }
    }

    /// The keys of a folded island's items: one block when the insertion is closed, one key at a time with the
    /// gap reserve around gaps when its upper side is open.
    private static func foldKeys(for items: [SlotItem], at insertion: Insertion) throws(StoreFailure) -> [OrderKey] {
        guard case .open = insertion.upper, !items.isEmpty else {
            return try items.isEmpty ? [] : keys(insertion.lower, insertion.upper, count: items.count, packing: insertion.packing)
        }
        var keys: [OrderKey] = []
        var lower = insertion.lower
        var previous: SlotContent?
        for item in items {
            let bound: KeyBound =
                switch (lower, previous, item.content) {
                case (.key(let key), .some(.gap), _), (.key(let key), _, .gap): .key(reserved(after: key))
                case (.key, _, _), (.open, _, _): lower
                }
            guard let key = try Self.keys(bound, .open, count: 1, packing: .againstLower).first else {
                throw TimelineSlots.invariant("order key allocation returned no key")
            }
            keys.append(key)
            lower = .key(key)
            previous = item.content
        }
        return keys
    }

    /// `count` keys between the bounds; an allocation failure is a broken invariant of the stored keys.
    static func keys(_ lower: KeyBound, _ upper: KeyBound, count: Int, packing: KeyPacking) throws(StoreFailure) -> [OrderKey] {
        do {
            return try OrderKey.between(lower, upper, count: count, packing: packing)
        } catch {
            throw TimelineSlots.invariant("order key allocation failed: \(error)")
        }
    }

    /// A bound `gapReserve - 1` majors above `key`, so the next key lands `gapReserve` above it; `key` itself
    /// when that would pass the largest major.
    static func reserved(after key: OrderKey) -> OrderKey {
        let raised = key.major.addingReportingOverflow(gapReserve - 1)
        return raised.overflow ? key : OrderKey(major: raised.partialValue)
    }

    /// The index ranges of the maximal runs of entries not yet placed.
    private static func unknownRuns(in entries: [BatchEntry]) -> [Range<Int>] {
        entries.indices.reduce(into: [Range<Int>]()) { runs, index in
            guard entries[index].position == nil else {
                return
            }
            if let last = runs.last, last.upperBound == index {
                runs[runs.count - 1] = last.lowerBound..<(index + 1)
            } else {
                runs.append(index..<(index + 1))
            }
        }
    }
}
