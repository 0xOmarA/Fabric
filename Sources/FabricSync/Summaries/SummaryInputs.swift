internal import FabricCore
internal import FabricStore

/// Which rooms and events a commit's dirty marks name for the summary (DC 4.1: only dirty scopes are read).
enum SummaryScopes {
    /// The inputs whose `.event` scopes name events that may move a room's latest item.
    static let eventInputs: [InputKind] = [.timeline, .decryption, .relations, .redactions]

    /// Every room named by a scope of the summary's inputs, in room-ID order.
    static func rooms(in dirty: DirtySet) -> [RoomId] {
        let rooms = RoomSummary.inputs.flatMap { dirty.scopes(of: $0) }.compactMap { scope -> RoomId? in
            switch scope.room {
            case .inside(let room): room
            case .outsideRooms: nil
            }
        }
        return Set(rooms).sorted()
    }

    /// Whether the commit changed the room's state or membership, which can change member names.
    static func touchesState(_ room: RoomId, in dirty: DirtySet) -> Bool {
        [InputKind.roomState, .membership].contains { kind in
            dirty.scopes(of: kind).contains { $0.room == .inside(room) }
        }
    }

    /// The interned events of `room` named by `.event` scopes of the event inputs, in integer order.
    static func changedEvents(of room: RoomId, in dirty: DirtySet, store txn: borrowing WriteTransaction) throws(StoreFailure)
        -> [EventNid]
    {
        var events: Set<EventNid> = []
        for kind in eventInputs {
            for case .event(let scopeRoom, let id) in dirty.scopes(of: kind) where scopeRoom == room {
                if case .interned(let reference) = try txn.lookup(id) {
                    events.insert(reference.nid)
                }
            }
        }
        return events.sorted()
    }
}

/// The activity key's update rule (DC 10.4).
///
/// A commit bumps a room when it places a candidate event (DC 10.3's types) at the room's live end through the
/// sync stream, creates an outgoing item in it, or delivers its invite: `bump_commit` becomes that commit and
/// `bump_ts` the newest bumping event's `origin_server_ts`, clamped, a tie-break only between rooms bumped by
/// the same commit. Pagination, context and fetched events never bump, so commit order (server arrival order)
/// keeps the key monotonic and comparable across rooms (R3).
enum ActivityBump {
    /// The room's activity key after this commit.
    static func next(
        old: ActivityKey, room: SummaryRoom, changed: [EventNid], commit: CommitSeq, reading: LatestEventReading,
        in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> ActivityKey {
        let placedBySync = try syncPlacedCandidates(room: room, changed: changed, commit: commit, reading: reading, in: txn)
        if let newest = placedBySync.max() {
            return ActivityKey(commit: commit.value, timestamp: newest)
        }
        let createdOutgoing = (try txn.query(OutgoingCreatedQuery.inCommit, Parameters(room.nid, commit)).first ?? 0) > 0
        let deliveredInvite: Bool =
            switch room.meta.ownMembership {
            case .invited, .knocked: try txn.query(InviteRowQuery.byRoom, room.nid).first?.receivedCommit == commit.value
            case .joined, .left, .banned: false
            }
        return createdOutgoing || deliveredInvite ? ActivityKey(commit: commit.value, timestamp: old.timestamp) : old
    }

    /// The `origin_server_ts` of every candidate this commit placed in the room's main sequence, when the
    /// commit applies a sync segment.
    private static func syncPlacedCandidates(
        room: SummaryRoom, changed: [EventNid], commit: CommitSeq, reading: LatestEventReading, in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> [Int64] {
        guard case .syncBatch = txn.origin, let main = try txn.query(MainSequenceQuery.ofRoom, room.nid).first?.sequence else {
            return []
        }
        var timestamps: [Int64] = []
        for event in changed {
            guard let slot = try txn.query(EventSlotQuery.ofEvent, event).first, slot.sequence == main,
                slot.insertedCommit == commit.value, case .candidate = try reading.candidacy(of: event, in: txn),
                let stored = try txn.query(RelationEventQuery.byNid, event).first
            else {
                continue
            }
            timestamps.append(stored.originTimestamp)
        }
        return timestamps
    }
}
