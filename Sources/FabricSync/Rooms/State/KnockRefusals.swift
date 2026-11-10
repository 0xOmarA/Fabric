internal import FabricCore
package import FabricStore

/// The refusals of the account's requests to join (`_index.md` "Knocking on rooms": a knock is rejected by kicking the
/// user), kept for a server that sends the refusing `leave` without `unsigned.prev_content` (DESIGN 3.16.2, [C60]).
///
/// A refusal is a `leave` another user sent over the account's `knock`. The own member event's `prev_content` says
/// what it replaced, and `RoomFacts.knockRefusal(of:in:)` reads it there; when the event states no previous membership,
/// only the store knew the knock it replaced, and only while the leave was being applied, since the knock's stripped
/// state goes with the transition. So the ingest of an own-membership transition records the refusal here
/// (`refused_knock`), the way `HeldRooms` decides a removal from the stored membership: the previous membership is the
/// one the event states, else the one the store held. Any other transition of the room's own membership ends the
/// record, so a record always belongs to the `leave` the room's state holds now.
///
/// ```swift
/// try KnockRefusals.follow(transition, event: event, account: me, room: room, nid: nid, in: &txn)
/// let refused = try KnockRefusals.recorded(nid, in: snapshot)
/// ```
package enum KnockRefusals {
    /// Applies an own-membership `transition` of `room`, decided from `event` when the delta carried the user's own
    /// member event: a `leave` another user sent over a `knock` records the refusal; every other transition ends one.
    static func follow(
        _ transition: OwnMembershipTransition, event: OwnMembershipEvent?, account: UserId, room: RoomId, nid: RoomNid, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        guard transition.to == .left, let event, event.sender != account, Self.previous(of: event, transition: transition) == .knocked else {
            try end(room, nid: nid, in: &txn)
            return
        }
        try txn.execute(RefusedKnockUpsert.row, Parameters(nid, try PendingCommit.read(in: txn)), effect: .changes([.membership: [.room(room)]]))
    }

    /// Ends the record of `room`, if it has one: a membership decided without an own member event names no sender, so it
    /// never records a refusal.
    static func end(_ room: RoomId, nid: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard try txn.query(RefusedKnockQuery.ofRoom, nid).first != nil else {
            return
        }
        try txn.execute(RefusedKnockDelete.row, nid, effect: .changes([.membership: [.room(room)]]))
    }

    /// Whether ingest recorded a refusal of the account's request to join the room `nid`.
    package static func recorded<T: RoomStateQuerying & ~Copyable>(_ nid: RoomNid, in txn: borrowing T) throws(StoreFailure) -> Bool {
        try txn.query(RefusedKnockQuery.ofRoom, nid).first != nil
    }

    /// The membership before `event`: the one its `unsigned.prev_content` states, else the one the store held.
    private static func previous(of event: OwnMembershipEvent, transition: OwnMembershipTransition) -> OwnMembership? {
        switch (event.previous, transition.from) {
        case (.stated(let stated), _): stated
        case (.notStated, .stored(let stored)): stored
        case (.notStated, .unseen): nil
        }
    }
}

/// A room's recorded refusal.
enum RefusedKnockQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The commit that recorded it.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT refused_commit FROM refused_knock WHERE room_nid = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Records or replaces a room's refusal.
enum RefusedKnockUpsert: StoreStatement {
    /// The upsert.
    case row

    /// Room, commit.
    typealias Bindings = Parameters<RoomNid, CommitSeq>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO refused_knock (room_nid, refused_commit) VALUES (?, ?) ON CONFLICT (room_nid) DO UPDATE SET refused_commit = excluded.refused_commit"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Ends a room's refusal.
enum RefusedKnockDelete: StoreStatement {
    /// The delete.
    case row

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString { "DELETE FROM refused_knock WHERE room_nid = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
