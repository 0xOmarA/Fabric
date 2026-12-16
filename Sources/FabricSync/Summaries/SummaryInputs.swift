internal import FabricCore
internal import FabricStore

/// Which rooms and events a commit's dirty marks name for the summary (DC 4.1: only dirty scopes are read).
///
/// The marks are grouped by room in one pass over the dirty set when the summary's `apply` starts, so each
/// room's lookups cost what that room changed: a catch-up segment marks thousands of events across a hundred
/// rooms, and scanning every mark again for every room made the grouping quadratic.
struct SummaryScopes {
    /// The inputs whose `.event` scopes name events that may move a room's latest item.
    static let eventInputs: [InputKind] = [.timeline, .decryption, .relations, .redactions]

    /// Every room named by a scope of the summary's inputs, in room-ID order.
    let rooms: [RoomId]
    /// The rooms whose state or membership the commit changed.
    private let stateRooms: Set<RoomId>
    /// The events named by `.event` scopes of the event inputs, by room.
    private let events: [RoomId: Set<EventId>]

    /// The grouping of `dirty`.
    init(_ dirty: DirtySet) {
        var rooms: Set<RoomId> = []
        for kind in RoomSummary.inputs {
            for scope in dirty.scopes(of: kind) {
                if case .inside(let room) = scope.room {
                    rooms.insert(room)
                }
            }
        }
        self.rooms = rooms.sorted()
        var stateRooms: Set<RoomId> = []
        for kind in [InputKind.roomState, .membership] {
            for scope in dirty.scopes(of: kind) {
                if case .inside(let room) = scope.room {
                    stateRooms.insert(room)
                }
            }
        }
        self.stateRooms = stateRooms
        var events: [RoomId: Set<EventId>] = [:]
        for kind in Self.eventInputs {
            for case .event(let room, let id) in dirty.scopes(of: kind) {
                events[room, default: []].insert(id)
            }
        }
        self.events = events
    }

    /// Whether the commit changed the room's state or membership, which can change member names.
    func touchesState(_ room: RoomId) -> Bool {
        stateRooms.contains(room)
    }

    /// The interned events of `room` named by `.event` scopes of the event inputs, in integer order.
    func changedEvents(of room: RoomId, store txn: borrowing WriteTransaction) throws(StoreFailure) -> [EventNid] {
        var nids: [EventNid] = []
        for id in events[room] ?? [] {
            if case .interned(let reference) = try txn.lookup(id) {
                nids.append(reference.nid)
            }
        }
        return nids.sorted()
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
        old: ActivityKey, room: SummaryRoom, changes: inout ChangedCandidates, commit: CommitSeq, in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> ActivityKey {
        if case .syncBatch = txn.origin, let newest = try changes.newestBump(placedBy: commit, in: txn) {
            return ActivityKey(commit: commit.value, timestamp: newest)
        }
        let createdOutgoing = (try txn.query(OutgoingSummarySQL.createdInCommit, Parameters(room.nid, commit)).first ?? 0) > 0
        let deliveredInvite: Bool =
            switch room.meta.ownMembership {
            case .invited, .knocked: try txn.query(SummaryInputSQL.invite, room.nid).first?.receivedCommit == commit.value
            case .joined, .left, .banned, .outsider: false
            }
        return createdOutgoing || deliveredInvite ? ActivityKey(commit: commit.value, timestamp: old.timestamp) : old
    }
}
