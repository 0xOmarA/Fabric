package import FabricCore
package import FabricStore
internal import FabricWork

/// What the history sync's member loading reads in one snapshot (owner 2026-11-22: "the messages, the profiles, the
/// people"): the joined conversations (spaces left out) whose member list is still partial (lazily loaded members,
/// `room_meta.member_coverage` 1), most recently active first, and how many `sync.loadMembers` intents are live now.
package struct HistoryMemberPlan: Sendable, Equatable {
    /// Conversations with a partial member list, most recently active first.
    package let partial: [RoomId]
    /// `sync.loadMembers` intents pending or awaiting their observation.
    package let live: Int

    /// A plan from its parts.
    package init(partial: [RoomId], live: Int) {
        self.partial = partial
        self.live = live
    }

    /// The plan in `snapshot`: two statements, one over the joined rooms, one over the intents of one kind.
    package static func read(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> HistoryMemberPlan {
        var partial: [RoomId] = []
        for row in try snapshot.query(PartialMembersQuery.joined, NoBindings()) {
            if let room = try? RoomId(row) {
                partial.append(room)
            }
        }
        let live = try snapshot.query(LiveMemberLoadsQuery.count, NoBindings()).first ?? 0
        return HistoryMemberPlan(partial: partial, live: Int(live))
    }
}

/// The joined conversations whose member list is partial, most recently active first.
enum PartialMembersQuery: StoreQuery {
    /// Joined rooms.
    case joined

    /// None.
    typealias Bindings = NoBindings
    /// The room ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.room_id FROM room_meta AS m
        JOIN room_ref AS r ON r.room_nid = m.room_nid
        LEFT JOIN room_summary AS y ON y.room_nid = m.room_nid
        WHERE m.own_membership = 1 AND m.member_coverage = 1 AND COALESCE(y.kind, 1) != 2
        ORDER BY COALESCE(y.bump_ts, 0) DESC, r.room_id
        """
    }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
}

/// How many `sync.loadMembers` intents are pending or awaiting their observation (`IntentState` 1 and 2).
enum LiveMemberLoadsQuery: StoreQuery {
    /// The count.
    case count

    /// None.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM intent WHERE kind = 'sync.loadMembers' AND state IN (1, 2)" }
    /// The work module's tables.
    var module: SchemaModuleID { WorkModule.id }
}
