internal import FabricCore
package import FabricStore
package import FabricWork

/// Computes again, once, the title of every stored conversation that names people who left it, when the naming rule
/// changed since the store last named them (lead, 2026-11-24): a summary stored by an older build keeps its title until
/// something happens in its room, and nothing happens in a conversation everyone else left, so "Empty room (was
/// @person:server)" would stay in the sidebar after an update that names that person by their display name. At the first
/// drain of a build whose rule is newer than the store's stamp, one chunk names every room whose stored title is an
/// empty room's and writes the stamp; later chunks take a few named rooms each and mark each room's state changed, so the
/// summary computes its title again in that transaction by today's rule (`RoomNameFacts`). A later launch finds the
/// stamp current and no room named, and does nothing.
///
/// The stamp and the names are `job_mark`s of this job, as `UnreadRuleRevisionJob` keeps its own (the stamp's item is
/// `revision`, its priority the revision; a room's item is its integer, eight bytes big-endian, at priority 0, so rooms
/// drain first): no table and no store version.
///
/// ```swift
/// try registry.register(RoomNameRuleRevisionJob())
/// ```
package struct RoomNameRuleRevisionJob: DeferredJob {
    /// `roomNameRule`.
    package static let name = JobName("roomNameRule")
    /// The app or the agent.
    package static let drainPolicy = DrainPolicy.anyOwner
    /// Level 2, as the unread rule's revision: a wrong title shows until it runs.
    package static let priority = JobPriority.high

    /// The naming rule's revision: 1, people who left an empty room named by their last display name, never their user ID.
    package static let revision: Int64 = 1

    /// The stamp's item.
    static let stampItem = Array("revision".utf8)
    /// Rooms named again per chunk: a handful of point reads each.
    private static let roomsPerChunk = 8

    /// The job.
    package init() {}

    /// What one chunk does.
    package enum Plan: Sendable {
        /// Name every room titled as an empty room and write the stamp.
        case nameRooms
        /// Mark these named rooms' state changed.
        case rename([JobMark])
    }

    /// Named rooms first; then, when the stamp is older than `revision` (or absent), the naming; drained otherwise.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<Plan> {
        let marks = try JobMarks.next(job: Self.name, limit: Self.roomsPerChunk + 1, in: snapshot)
        let rooms = marks.filter { $0.item != Self.stampItem }.prefix(Self.roomsPerChunk)
        if !rooms.isEmpty {
            return .chunk(.rename(Array(rooms)))
        }
        return Self.stamp(of: marks) >= Self.revision ? .drained : .chunk(.nameRooms)
    }

    /// Nothing to do off the transaction.
    package func compute(_ plan: Plan) async throws(JobFailure) -> Plan {
        plan
    }

    /// Names the rooms and writes the stamp (unless another owner already did), or marks named rooms' state changed.
    package func commit(_ output: Plan, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        switch output {
        case .nameRooms:
            guard Self.stamp(of: try JobMarks.next(job: Self.name, limit: 1, in: txn).filter { $0.item == Self.stampItem }) < Self.revision else {
                return .progressed(processed: 0)
            }
            let rooms = try txn.query(EmptyTitledRoomsQuery.all, NoBindings())
            for room in rooms {
                try JobMarks.add(job: Self.name, item: Self.item(room), priority: MarkPriority(0), in: &txn)
            }
            try JobMarks.remove(job: Self.name, item: Self.stampItem, in: &txn)
            try JobMarks.add(job: Self.name, item: Self.stampItem, priority: MarkPriority(Self.revision), in: &txn)
            return .progressed(processed: rooms.count)
        case .rename(let marks):
            for mark in marks {
                let value = mark.item.reduce(Int64(0)) { ($0 << 8) | Int64($1) }
                // Marking the room's state recomputes its summary in this transaction (`RoomSummary`), its title included.
                let effect: StatementEffect =
                    if let nid = try? RoomNid(value), case .interned(let room) = try txn.identifier(of: nid) {
                        .changes([.roomState: [.room(room)]])
                    } else {
                        .bookkeeping
                    }
                try JobMarks.remove(job: Self.name, item: mark.item, effect: effect, in: &txn)
            }
            return .progressed(processed: marks.count)
        }
    }

    /// The mark item of `room`: its integer, eight bytes big-endian.
    static func item(_ room: RoomNid) -> [UInt8] {
        (0..<8).reversed().map { UInt8(truncatingIfNeeded: room.value >> (Int64($0) * 8)) }
    }

    /// The revision `marks` stamp; 0 when they hold no stamp (every store before revision 1).
    static func stamp(of marks: [JobMark]) -> Int64 {
        marks.first { $0.item == stampItem }?.priority.value ?? 0
    }
}

/// The rooms whose stored title is an empty room's (`NameSource.emptyWas`, code 4).
enum EmptyTitledRoomsQuery: StoreQuery {
    /// Every such room.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// The room.
    typealias Row = RoomNid

    /// The SQL; one pass over the summaries, once per naming rule revision.
    var sql: StaticString { "SELECT room_nid FROM room_summary WHERE name_source = 4 ORDER BY room_nid" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs once per naming rule revision.
    var heat: StatementHeat { .ordinary }
}
