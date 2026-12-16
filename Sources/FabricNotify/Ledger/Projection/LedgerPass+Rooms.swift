internal import FabricCore
internal import FabricStore
internal import FabricSync

/// The per-room steps of PN 1.7.4.
extension LedgerPass {
    /// Runs the steps for one dirty room.
    mutating func room(_ roomId: RoomId, marks: LedgerMarks, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .interned(let room) = try txn.lookup(roomId) else {
            return
        }
        if marks.healthRooms.contains(roomId) {
            try quarantineAlert(room: room, roomId: roomId, in: &txn)
        }
        guard let meta = try TimelineReads.meta(of: room, in: txn) else {
            return
        }
        let main = try TimelineReads.mainSequence(of: room, in: txn)
        let placed = try placedEvents(of: roomId, marks: marks, main: main, in: txn)
        let stored = try txn.query(LedgerStateSQL.roomHorizon, room).first
        if case .initialSkeleton = origin {
            let newest = try main.flatMap { sequence throws(StoreFailure) in try TimelineReads.newestEarlierItem(in: sequence, before: commit &+ 1, in: txn) }
            let horizon = HorizonRow(key: newest.map(OrderBytes.after) ?? OrderBytes.start, cause: .initialLogin, membershipEpoch: meta.membershipEpoch)
            if horizon != stored {
                try writeHorizon(horizon, room: room, roomId: roomId, in: &txn)
            }
            try recordHistoryMentions(room: room, roomId: roomId, membership: meta.membership, marks: marks, intaken: { _ in false }, in: &txn)
            return
        }
        let horizon = try settleHorizon(stored, meta: meta, room: room, roomId: roomId, main: main, placed: placed, in: &txn)
        var reduction = RoomReduction(room: room, roomId: roomId, account: configuration.account, membership: meta.membership)
        try inviteCandidate(room: room, roomId: roomId, meta: meta, in: &txn)
        if let main {
            try notePageWork(room: room, main: main, placed: placed, in: txn)
        }
        if let horizon {
            for event in placed where horizon.admits(event.placement.key) && event.event.sender != own {
                try intake(event, room: room, roomId: roomId, reduction: &reduction, in: &txn)
            }
            try recordArrivals(placed.filter { horizon.admits($0.placement.key) }, room: room, in: &txn)
        }
        try reevaluate(room: room, roomId: roomId, decrypted: marks.decryptedEvents[roomId] ?? [], context: marks.contextRooms.contains(roomId), in: &txn)
        try settleArrivals(decrypted: marks.decryptedEvents[roomId] ?? [], room: room, roomId: roomId, in: &txn)
        try recordHistoryMentions(
            room: room, roomId: roomId, membership: meta.membership, marks: marks,
            intaken: { placement in placement.sequence == main && horizon?.admits(placement.key) == true }, in: &txn)
        let through = marks.needsFullReduction(roomId) ? nil : reduction.checkedMainThrough
        try reduce(room: room, roomId: roomId, reduction: &reduction, mainThrough: through, in: &txn)
        try updateEdits(placed: placed, room: room, roomId: roomId, in: &txn)
        if marks.contextRooms.contains(roomId) {
            try updateSenderLabels(room: room, roomId: roomId, in: &txn)
        }
        try ringChanges(room: room, roomId: roomId, membership: meta.membership, in: &txn)
        if marks.timelineRooms.contains(roomId), let main {
            try gapWork(room: room, roomId: roomId, main: main, horizon: horizon, placed: placed, in: &txn)
        }
    }

    /// The events of `roomId` this transaction first placed in its main sequence, in key order.
    func placedEvents(of roomId: RoomId, marks: LedgerMarks, main: SequenceID?, in txn: borrowing WriteTransaction) throws(StoreFailure) -> [PlacedEvent] {
        guard let main, let events = marks.timelineEvents[roomId] else {
            return []
        }
        var placed: [PlacedEvent] = []
        for event in events {
            guard case .interned(let reference) = try txn.lookup(event), let placement = try TimelineReads.placement(of: reference.nid, in: txn),
                placement.sequence == main, placement.insertedCommit == commit, let stored = try EventReads.event(reference.nid, in: txn)
            else {
                continue
            }
            placed.append(PlacedEvent(id: event, event: stored, placement: placement))
        }
        return placed.sorted { OrderBytes.precedes($0.placement.key, $1.placement.key) }
    }

    /// Steps 1 of PN 1.7.4: a room first seen after a continuity loss gets a horizon just below its newest event;
    /// an own transition into `joined` sets one just below the live end at the transition; a placed own join
    /// transition event raises it to just below that event, so pre-join events of the same page or batch are below
    /// it. Returns the horizon in force, `nil` for a room the user is not joined to and that has none.
    private mutating func settleHorizon(
        _ stored: HorizonRow?, meta: LedgerRoomMeta, room: RoomNid, roomId: RoomId, main: SequenceID?, placed: [PlacedEvent],
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> HorizonRow? {
        var horizon = stored
        if stored == nil, case .stream(_, _, _, .skeletonAfterContinuityLoss) = origin, let newest = placed.last {
            horizon = HorizonRow(key: newest.placement.key, cause: .firstSeenAfterContinuityLoss, membershipEpoch: meta.membershipEpoch)
        } else if meta.membership == .joined, stored.map({ $0.membershipEpoch < meta.membershipEpoch }) ?? true {
            let earlier = try main.flatMap { sequence throws(StoreFailure) in try TimelineReads.newestEarlierItem(in: sequence, before: commit, in: txn) }
            horizon = HorizonRow(key: earlier.map(OrderBytes.after) ?? OrderBytes.start, cause: .joined, membershipEpoch: meta.membershipEpoch)
        }
        if let current = horizon {
            for event in placed where current.admits(event.placement.key) {
                guard case .transition = try OwnJoinClassifier.kind(of: event.event, ownUser: configuration.account, in: txn) else {
                    continue
                }
                horizon = HorizonRow(key: event.placement.key, cause: .joined, membershipEpoch: meta.membershipEpoch)
            }
        }
        if let current = horizon, let late = try lateJoin(room: room, placed: placed, admittedBy: current, in: txn) {
            horizon = HorizonRow(key: late, cause: .joined, membershipEpoch: meta.membershipEpoch)
            lateJoins.insert(room)
        }
        if let horizon, horizon != stored {
            try writeHorizon(horizon, room: room, roomId: roomId, in: &txn)
        }
        return horizon
    }

    /// The key of an own join an earlier transaction placed, above `horizon`, that an own member event placed in this
    /// transaction right before it (no gap between) now classifies as the transition (PN 1.7.3): without
    /// `prev_content` or `replaces_state` (a server may leave both out) the join that a gap-fill page placed as its
    /// oldest event is unclassified until the next page places the own member event before it, and only then can the
    /// horizon be raised to it, so the pre-join events of that page and later ones stay below it.
    private func lateJoin(room: RoomNid, placed: [PlacedEvent], admittedBy horizon: HorizonRow, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> [UInt8]?
    {
        let ownMembers = placed.filter { event in
            event.event.type == "m.room.member" && event.event.stateKey.map { $0.utf8.elementsEqual(configuration.account.rawValue.utf8) } == true
        }
        guard let newest = ownMembers.last,
            case .found(let next, _) = try AdjacentOwnMember.after(newest.event.nid, room: room, account: configuration.account, in: txn),
            let joinEvent = try EventReads.event(next, in: txn), let slot = try TimelineReads.placement(of: next, in: txn),
            slot.role == .main, slot.insertedCommit != commit, horizon.admits(slot.key),
            case .transition = try OwnJoinClassifier.kind(of: joinEvent, ownUser: configuration.account, in: txn)
        else {
            return nil
        }
        return slot.key
    }

    /// Writes a room's horizon.
    func writeHorizon(_ horizon: HorizonRow, room: RoomNid, roomId: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(
            LedgerStateSQL.upsertHorizon, Parameters(room, horizon.key, horizon.cause, commit, horizon.membershipEpoch), effect: CandidateStore.effect(roomId))
    }
}

/// One event first placed in main in this transaction (PN 5.1 `PlacedEvent`).
struct PlacedEvent {
    /// Its ID.
    let id: EventId
    /// Its stored row.
    let event: StoredEvent
    /// Where it was placed.
    let placement: EventPlacement
}
