package import FabricCore
package import FabricStore

/// The rooms the room list keeps after the user stopped belonging to them (DC 10.5; owner decision 16, answer 18):
/// a room whose own membership became `ban`, or `leave` sent by another user (a removal), over a previous `join` stays
/// in the list as a held room until it is forgotten or removed from the list, across relaunches and continuity
/// resets (which delete nothing, DC 6.8), so the user sees what happened and decides when the room goes.
///
/// The rule reads the user's own member event of a stream delta (`OwnMembershipEvent`): the previous membership is the
/// one its `unsigned.prev_content` states, else the one the store held before it. A held room carries its kind, the
/// event's sender and its stated reason; an unban (a `leave` by another user over a held ban) turns banned into
/// removed; a join, an invite or a knock ends the hold, so the room becomes a joined or an invite row; a `leave` the
/// user sent, from this Mac or another device, drops the room as it always did. A membership decided without an own
/// member event (a section that contradicts the store, read back from the server, or an intent's recorded outcome)
/// names no sender, so it never starts a hold; it ends one only by entering an active membership.
///
/// A held room leaves the list through `drop(_:in:)` (Remove from List: no request, its history scheduled for the
/// forgotten-room compaction of DC 16) or `release(_:in:)` (a forget the server accepted). Every write marks
/// `membership` at the room, so `RoomListOrder` rewrites its entry in the same commit.
///
/// ```swift
/// switch try RoomFacts(account: me).hold(of: room, in: snapshot) {
/// case .held(let held): held.kind      // .removed or .banned, with held.sender and held.reason
/// case .notHeld: ...
/// }
/// ```
package enum HeldRooms {
    /// Applies the rule to an own-membership `transition` of `room`, decided from `event` when the delta carried the
    /// user's own member event.
    static func follow(
        _ transition: OwnMembershipTransition, event: OwnMembershipEvent?, account: UserId, room: RoomId, nid: RoomNid, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        switch transition.to {
        case .joined, .invited, .knocked:
            try release(room, nid: nid, in: &txn)
        case .outsider:
            return
        case .left, .banned:
            guard let event else {
                return
            }
            guard event.sender != account else {
                try release(room, nid: nid, in: &txn)
                return
            }
            let previous: OwnMembership? =
                switch (event.previous, transition.from) {
                case (.stated(let stated), _): stated
                case (.notStated, .stored(let stored)): stored
                case (.notStated, .unseen): nil
                }
            let held = try txn.query(HeldRoomRowQuery.ofRoom, nid).first != nil
            guard previous == .joined || held else {
                try release(room, nid: nid, in: &txn)
                return
            }
            let kind: HeldKind = transition.to == .banned ? .banned : .removed
            let commit = try PendingCommit.read(in: txn)
            try txn.execute(
                HeldRoomUpsert.row, Parameters(nid, kind, try txn.intern(event.sender), event.reason, commit),
                effect: .changes([.membership: [.room(room)]]))
        }
    }

    /// Whether an unseen room of a skeleton's `leave` section is kept: only a removal or a ban over a `join` its own
    /// member event states (DC 6.5, `include_leave`); the rooms the user left, and those it never joined, stay out of
    /// a new store.
    static func keepsUnseenLeave(_ event: OwnMembershipEvent?, account: UserId) -> Bool {
        guard let event, event.sender != account, case .stated(.joined) = event.previous else {
            return false
        }
        switch event.membership {
        case .left, .banned: return true
        case .joined, .invited, .knocked, .outsider: return false
        }
    }

    /// Ends the hold of `room`, if it has one: a forget the server accepted, or a membership that brings the room back.
    package static func release(_ room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .interned(let nid) = try txn.lookup(room) else {
            return
        }
        try release(room, nid: nid, in: &txn)
    }

    /// Remove from List (DC 10.5, W14.3's `RoomActions.removeFromList`): drops the held room from the list without any
    /// request and schedules its history for the forgotten-room compaction (DC 16). A room that is not held is left
    /// as it is.
    package static func drop(_ room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) -> HeldRoomDrop {
        guard case .interned(let nid) = try txn.lookup(room), try txn.query(HeldRoomRowQuery.ofRoom, nid).first != nil else {
            return .notHeld
        }
        try release(room, nid: nid, in: &txn)
        try ForgottenRooms.schedule(room, in: &txn)
        return .dropped
    }

    /// The hold of `room` in `store`.
    static func hold<Store: RoomStateQuerying & ~Copyable>(of room: RoomNid, in store: borrowing Store) throws(StoreFailure) -> RoomHold {
        guard let row = try store.query(HeldRoomRowQuery.ofRoom, room).first else {
            return .notHeld
        }
        return .held(row)
    }

    /// Deletes the room's hold row, marking `membership` when there was one.
    private static func release(_ room: RoomId, nid: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard try txn.query(HeldRoomRowQuery.ofRoom, nid).first != nil else {
            return
        }
        try txn.execute(HeldRoomDelete.row, nid, effect: .changes([.membership: [.room(room)]]))
    }
}

/// Whether a room is held in the list (DC 10.5).
package enum RoomHold: Sendable, Equatable {
    /// The room is not held: it is listed by its membership, or not listed.
    case notHeld
    /// The room is held after a removal or a ban.
    case held(HeldRoom)
}

/// A held room as the list, the Conversation menu, Details and the composer bar show it.
package struct HeldRoom: Sendable, Equatable, SQLRowDecodable {
    /// Removed or banned.
    package let kind: HeldKind
    /// Who removed or banned the user (or lifted the ban).
    package let sender: UserId
    /// The reason the membership event states.
    package let reason: String?

    /// A held room from its parts.
    package init(kind: HeldKind, sender: UserId, reason: String?) {
        self.kind = kind
        self.sender = sender
        self.reason = reason
    }

    /// Decodes `kind, user_id, reason`; a sender that no longer validates is `corruptRow(.outOfRange)`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        kind = try row.code(HeldKind.self, 0)
        let text = try row.text(1)
        guard let sender = try? UserId(text) else {
            throw row.failure(1, .outOfRange)
        }
        self.sender = sender
        reason = try row.optionalText(2)
    }
}

/// What Remove from List did.
package enum HeldRoomDrop: Sendable, Equatable {
    /// The held room left the list and waits for the forgotten-room compaction.
    case dropped
    /// The room was not held (already gone, joined again, or never held): nothing changed.
    case notHeld
}

/// A room's hold (hot: per listed left or banned room).
enum HeldRoomRowQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The hold.
    typealias Row = HeldRoom

    /// The SQL.
    var sql: StaticString {
        "SELECT h.kind, u.user_id, h.reason FROM held_room AS h JOIN user_ref AS u ON u.user_nid = h.sender_nid WHERE h.room_nid = ?"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per listed left or banned room.
    var heat: StatementHeat { .hot }
}

/// Writes or replaces a room's hold.
enum HeldRoomUpsert: StoreStatement {
    /// The upsert.
    case row

    /// Room, kind, sender, reason, commit.
    typealias Bindings = Parameters<RoomNid, HeldKind, UserNid, String?, CommitSeq>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO held_room (room_nid, kind, sender_nid, reason, held_commit) VALUES (?, ?, ?, ?, ?)
        ON CONFLICT (room_nid) DO UPDATE SET kind = excluded.kind, sender_nid = excluded.sender_nid, reason = excluded.reason,
          held_commit = excluded.held_commit
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Deletes a room's hold.
enum HeldRoomDelete: StoreStatement {
    /// The delete.
    case row

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString { "DELETE FROM held_room WHERE room_nid = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
