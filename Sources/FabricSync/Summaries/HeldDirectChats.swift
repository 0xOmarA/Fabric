internal import FabricCore
internal import FabricStore

/// A guest's accepted direct invites (`direct_held`, DC 9.5, 9.10): a guest may not write `m.direct`, so the join that
/// accepts a direct invite records the room with its inviter here, in the transaction that reads the invite, and
/// directness counts a held row, so the chat stays direct after its invite row is gone. The upgrade publishes each row
/// as an `m.direct` edit and deletes it; a successor of a tombstoned direct chat gets a copy (`MigrateRoomSettingsKind`'s
/// guest variant). Each write marks the room's `accountData`, the mark a `direct_entry` change makes, so its summary's
/// directness is recomputed.
///
/// ```swift
/// try HeldDirectChats.hold(room: nid, roomId: room, inviter: inviterNid, in: &txn)
/// let direct = try HeldDirectChats.isHeld(nid, in: snapshot)
/// ```
enum HeldDirectChats {
    /// Records `room` as a direct chat with `inviter`.
    static func hold(room: RoomNid, roomId: RoomId, inviter: UserNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(HeldDirectWrite.hold, Parameters(room, inviter), effect: .changes([.accountData: [.room(roomId)]]))
    }

    /// Whether `room` is a held direct chat.
    static func isHeld<Store: RoomStateQuerying & ~Copyable>(_ room: RoomNid, in store: borrowing Store) throws(StoreFailure) -> Bool {
        try !store.query(HeldDirectQuery.ofRoom, room).isEmpty
    }

    /// The inviter `room` is held under, if any.
    static func inviter(of room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> UserNid? {
        try txn.query(HeldDirectQuery.ofRoom, room).first
    }

    /// Every held row, in room order.
    static func all(in txn: borrowing WriteTransaction) throws(StoreFailure) -> [HeldDirectChat] {
        try txn.query(HeldDirectRowsQuery.all, NoBindings())
    }

    /// Deletes the row of `room` (published after an upgrade).
    static func release(room: RoomNid, roomId: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(HeldDirectDelete.room, room, effect: .changes([.accountData: [.room(roomId)]]))
    }
}

/// One held direct chat.
struct HeldDirectChat: Sendable, Equatable, SQLRowDecodable {
    /// The room.
    let room: RoomNid
    /// The member who invited the guest.
    let inviter: UserNid

    /// Decodes `room_nid, inviter_nid`; a value that is not an integer identifier is `corruptRow`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let rawRoom = try row.int64(0)
        let rawInviter = try row.int64(1)
        do {
            room = try RoomNid(rawRoom)
        } catch {
            throw row.failure(0, .outOfRange)
        }
        do {
            inviter = try UserNid(rawInviter)
        } catch {
            throw row.failure(1, .outOfRange)
        }
    }
}

/// Holds one room.
private enum HeldDirectWrite: StoreStatement {
    /// The row, in the commit that writes it.
    case hold

    /// Room and inviter.
    typealias Bindings = Parameters<RoomNid, UserNid>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT OR REPLACE INTO direct_held (room_nid, inviter_nid, held_commit)
        VALUES (?1, ?2, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The inviter of one held room.
private enum HeldDirectQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The inviter.
    typealias Row = UserNid

    /// The SQL.
    var sql: StaticString { "SELECT inviter_nid FROM direct_held WHERE room_nid = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Every held row.
private enum HeldDirectRowsQuery: StoreQuery {
    /// All rows.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One row.
    typealias Row = HeldDirectChat

    /// The SQL; a guest holds a handful of rows.
    var sql: StaticString { "SELECT room_nid, inviter_nid FROM direct_held ORDER BY room_nid" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Deletes one held row.
private enum HeldDirectDelete: StoreStatement {
    /// By room.
    case room

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString { "DELETE FROM direct_held WHERE room_nid = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
