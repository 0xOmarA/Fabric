internal import FabricCore
package import FabricStore
package import FabricWork

/// Recounts every room once when the counting rule changed since the store last counted (the owner's report R18): the
/// stored totals and thread summaries of a store written under an older rule stay as they were until something happens
/// in each room, so a conversation held unread only by replies in a thread the person does not follow would keep its
/// stuck count after an update, and a thread the person was mentioned in would not be theirs. At the first drain of a
/// build whose rule is newer than the store's stamp, one chunk names every counted room and writes the stamp; later
/// chunks take a few named rooms each, recompute their thread summaries (`RelationsIndex.refreshThreadSummaries`) and
/// recount them (`UnreadCounts.rebuildRoom`), in the background. A later launch finds the stamp current and no room
/// named, and does nothing.
///
/// The stamp and the names are `job_mark`s of this job (the stamp's item is `revision`, its priority the revision; a
/// room's item is its integer, eight bytes big-endian, at priority 0, so rooms drain first), as `ProjectionAuditJob`
/// keeps its cursor: no table and no store version.
///
/// ```swift
/// try registry.register(UnreadRuleRevisionJob(counts: counts, relations: relations))
/// ```
package struct UnreadRuleRevisionJob: DeferredJob {
    /// `unreadRule`.
    package static let name = JobName("unreadRule")
    /// The app or the agent.
    package static let drainPolicy = DrainPolicy.anyOwner
    /// Level 2.
    package static let priority = JobPriority.high

    /// The counting rule's revision: 1, every thread's replies counted in the room's total; 2, only the threads the user
    /// follows, a mention in a thread following it (R18); 3, no thread's plain replies, only the replies that mention the
    /// user, in any thread (R18, as Slack counts a channel: reading the conversation clears its count).
    package static let revision: Int64 = 3

    /// The stamp's item.
    static let stampItem = Array("revision".utf8)
    /// Rooms recounted per chunk, as `UnreadRecountJob` does, well under the 50 ms chunk budget.
    private static let roomsPerChunk = 4

    /// The counts a room is rebuilt with.
    private let counts: UnreadCounts
    /// The thread summaries a room's are recomputed with.
    private let relations: RelationsIndex

    /// A job rebuilding with `counts` and `relations`.
    package init(counts: UnreadCounts, relations: RelationsIndex) {
        self.counts = counts
        self.relations = relations
    }

    /// What one chunk does.
    package enum Plan: Sendable {
        /// Name every counted room and write the stamp.
        case nameRooms
        /// Recompute and recount these named rooms.
        case recount([JobMark])
    }

    /// Named rooms first; then, when the stamp is older than `revision` (or absent), the naming; drained otherwise.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<Plan> {
        let marks = try JobMarks.next(job: Self.name, limit: Self.roomsPerChunk + 1, in: snapshot)
        let rooms = marks.filter { $0.item != Self.stampItem }.prefix(Self.roomsPerChunk)
        if !rooms.isEmpty {
            return .chunk(.recount(Array(rooms)))
        }
        return Self.stamp(of: marks) >= Self.revision ? .drained : .chunk(.nameRooms)
    }

    /// Nothing to do off the transaction.
    package func compute(_ plan: Plan) async throws(JobFailure) -> Plan {
        plan
    }

    /// Names the rooms and writes the stamp (unless another owner already did), or recomputes and recounts named rooms.
    package func commit(_ output: Plan, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        switch output {
        case .nameRooms:
            guard Self.stamp(of: try JobMarks.next(job: Self.name, limit: 1, in: txn).filter { $0.item == Self.stampItem }) < Self.revision else {
                return .progressed(processed: 0)
            }
            let rooms = try txn.query(UnreadCountedRoomsQuery.all, NoBindings())
            for room in rooms {
                try JobMarks.add(job: Self.name, item: UnreadRecountJob.item(room), priority: MarkPriority(0), in: &txn)
            }
            try JobMarks.remove(job: Self.name, item: Self.stampItem, in: &txn)
            try JobMarks.add(job: Self.name, item: Self.stampItem, priority: MarkPriority(Self.revision), in: &txn)
            return .progressed(processed: rooms.count)
        case .recount(let marks):
            for mark in marks {
                let value = mark.item.reduce(Int64(0)) { ($0 << 8) | Int64($1) }
                if let nid = try? RoomNid(value), case .interned(let room) = try txn.identifier(of: nid) {
                    try relations.refreshThreadSummaries(of: room, in: &txn)
                    try counts.rebuildRoom(room, in: &txn)
                }
                try JobMarks.remove(job: Self.name, item: mark.item, in: &txn)
            }
            return .progressed(processed: marks.count)
        }
    }

    /// The revision `marks` stamp; 1 when they hold no stamp (every store before revision 2).
    static func stamp(of marks: [JobMark]) -> Int64 {
        marks.first { $0.item == stampItem }?.priority.value ?? 1
    }
}

/// The rooms whose counts are stored: one room-total row each.
enum UnreadCountedRoomsQuery: StoreQuery {
    /// Every counted room.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// The room.
    typealias Row = RoomNid

    /// The SQL; `room_unread` holds one total row per joined room, never a large table.
    var sql: StaticString { "SELECT room_nid FROM room_unread WHERE thread = 1 ORDER BY room_nid" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs once per counting rule revision.
    var heat: StatementHeat { .ordinary }
}
