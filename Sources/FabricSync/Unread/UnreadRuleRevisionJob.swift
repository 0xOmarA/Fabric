internal import FabricCore
package import FabricStore
package import FabricWork

/// Recounts every room once when the counting rule changed since the store last counted (the owner's report R18): the
/// stored totals of a store written under an older rule stay as they were until something happens in each room, so a
/// conversation held unread only by replies in a thread the person does not follow would keep its stuck count after an
/// update. At the first drain of a build whose rule is newer than the store's stamp, one chunk names every counted room
/// for `UnreadRecountJob` and writes the stamp, so the recount runs once, in the background, a few rooms per chunk, and
/// a later launch finds the stamp current and does nothing.
///
/// The stamp is a `job_mark` of this job (item `revision`, the revision as its priority), as `ProjectionAuditJob` keeps
/// its cursor: no table or store version.
///
/// ```swift
/// try registry.register(UnreadRuleRevisionJob())
/// ```
package struct UnreadRuleRevisionJob: DeferredJob {
    /// `unreadRule`.
    package static let name = JobName("unreadRule")
    /// The app or the agent.
    package static let drainPolicy = DrainPolicy.anyOwner
    /// Level 2.
    package static let priority = JobPriority.high

    /// The counting rule's revision: 1, every thread's replies counted in the room's total; 2, only the threads the user
    /// follows (R18).
    package static let revision: Int64 = 2

    /// The stamp's item.
    static let stampItem = Array("revision".utf8)

    /// A job.
    package init() {}

    /// One chunk when the stamp is older than `revision` (or absent); drained otherwise.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<Int64> {
        let stamped = try Self.stamp(in: snapshot)
        return stamped >= Self.revision ? .drained : .chunk(stamped)
    }

    /// Nothing to do off the transaction.
    package func compute(_ plan: Int64) async throws(JobFailure) -> Int64 {
        plan
    }

    /// Names every counted room for the recount job and writes the stamp, unless another owner already did.
    package func commit(_ output: Int64, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        guard try Self.stamp(in: txn) < Self.revision else {
            return .progressed(processed: 0)
        }
        let rooms = try txn.query(UnreadCountedRoomsQuery.all, NoBindings())
        for room in rooms {
            try JobMarks.add(job: UnreadRecountJob.name, item: UnreadRecountJob.item(room), priority: MarkPriority(0), in: &txn)
        }
        try JobMarks.remove(job: Self.name, item: Self.stampItem, in: &txn)
        try JobMarks.add(job: Self.name, item: Self.stampItem, priority: MarkPriority(Self.revision), in: &txn)
        return .progressed(processed: rooms.count)
    }

    /// The stored revision; 1 when no stamp was written (every store before revision 2).
    static func stamp(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int64 {
        try JobMarks.next(job: name, limit: 4, in: snapshot).first { $0.item == stampItem }?.priority.value ?? 1
    }

    /// The stored revision inside a write transaction.
    static func stamp(in txn: borrowing WriteTransaction) throws(StoreFailure) -> Int64 {
        try JobMarks.next(job: name, limit: 4, in: txn).first { $0.item == stampItem }?.priority.value ?? 1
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
