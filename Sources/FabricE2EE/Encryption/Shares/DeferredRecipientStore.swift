package import FabricCore
package import FabricStore

/// The repository of `deferred_recipient` (EI 1.5, 1.17): the users of an outbound session whose device list had
/// not arrived when the bounded wait expired. Each got one `m.no_olm` notice to all its devices; when its list
/// arrives, its devices get shares from the index recorded here, and the row goes. Each insert and delete also keeps
/// the user's row of `withheld_share` (`WithheldShareRecord`), which outlives these rows at rotation.
///
/// ```swift
/// try DeferredRecipientStore.insert(DeferredRecipient(user: carol, fromIndex: 4), session: session, room: room, in: &txn)
/// let waiting = try DeferredRecipientStore.recipients(of: session, in: txn)
/// ```
package enum DeferredRecipientStore {
    /// The users of `session` whose device list had not arrived when the bounded wait expired (EI 1.17).
    package static func recipients(of session: MegolmSessionId, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> [DeferredRecipient]
    {
        try txn.query(DeferredQuery.ofSession, session.rawValue)
    }

    /// Records a deferred recipient of `session`, entitled to the key from `fromIndex`.
    package static func insert(
        _ recipient: DeferredRecipient, session: MegolmSessionId, room: RoomId, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(
            DeferredInsert.insert, Parameters(session.rawValue, recipient.user, Int64(recipient.fromIndex)),
            effect: .changes([.outgoing: [.room(room)]]))
        try WithheldShareRecord.deferred(recipient, session: session, in: &txn)
    }

    /// Removes a deferred recipient once its devices have shares, or once it is no longer a recipient.
    package static func delete(
        user: UserNid, session: MegolmSessionId, room: RoomId, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(DeferredDelete.one, Parameters(session.rawValue, user), effect: .changes([.outgoing: [.room(room)]]))
        try WithheldShareRecord.deferredResolved(user: user, session: session, in: &txn)
    }

    /// The room sessions that hold `user` as a deferred recipient, each with its room: the shares owed to `user`
    /// once its device list arrives, the room's current session and its replaced sessions kept for owed devices
    /// (`RetiredOutboundStore`, the audit's A-1) alike.
    package static func sessions(awaiting user: UserNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> [DeferredSession] {
        try txn.query(DeferredByUserQuery.ofUser, user)
    }

    /// Removes every deferred recipient of a discarded session.
    package static func deleteSession(_ session: MegolmSessionId, room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(DeferredSessionDelete.all, session.rawValue, effect: .changes([.outgoing: [.room(room)]]))
    }
}

/// A user of a session with no device list when the bounded wait expired.
package struct DeferredRecipient: Sendable, Equatable, SQLRowDecodable {
    /// The user.
    package let user: UserNid
    /// The first message index the user is entitled to.
    package let fromIndex: UInt32

    /// A deferred recipient from its parts.
    package init(user: UserNid, fromIndex: UInt32) {
        self.user = user
        self.fromIndex = fromIndex
    }

    /// Decodes `user_nid, from_index`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        user = try row.userNid(0)
        fromIndex = try ShareIndex.decode(row, 1)
    }
}

/// A room session that owes a deferred recipient its key.
package struct DeferredSession: Sendable, Equatable, SQLRowDecodable {
    /// The room of the session.
    package let room: RoomNid
    /// The session's ID as stored.
    package let session: String

    /// Decodes `room_nid, session_id`; a non-positive room is `corruptRow(.outOfRange)`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        let raw = try row.int64(0)
        do {
            room = try RoomNid(raw)
        } catch {
            throw row.failure(0, .outOfRange)
        }
        session = try row.text(1)
    }
}

/// Reads the room sessions that hold one user as a deferred recipient.
private enum DeferredByUserQuery: StoreQuery {
    /// By user.
    case ofUser

    /// The user.
    typealias Bindings = UserNid
    /// One session with its room.
    typealias Row = DeferredSession

    /// The SQL: `deferred_recipient` holds rows only while a key is owed, and `outbound_megolm` one row per room.
    var sql: StaticString {
        """
        SELECT o.room_nid, d.session_id FROM deferred_recipient AS d
        JOIN outbound_megolm AS o ON o.session_id = d.session_id
        WHERE d.user_nid = ?1
        UNION ALL
        SELECT r.room_nid, d.session_id FROM deferred_recipient AS d
        JOIN retired_outbound AS r ON r.session_id = d.session_id
        WHERE d.user_nid = ?1
        ORDER BY 1
        """
    }

    /// Runs once per user a device query answered, not per event.
    var heat: StatementHeat { .ordinary }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Reads one session's deferred recipients.
private enum DeferredQuery: StoreQuery {
    /// By session.
    case ofSession

    /// The session ID.
    typealias Bindings = String
    /// One deferred recipient.
    typealias Row = DeferredRecipient

    /// The SQL.
    var sql: StaticString { "SELECT user_nid, from_index FROM deferred_recipient WHERE session_id = ? ORDER BY user_nid" }

    /// Runs per encrypted send.
    var heat: StatementHeat { .hot }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Inserts a deferred recipient.
private enum DeferredInsert: StoreStatement {
    /// The insert.
    case insert

    /// Session, user and first index.
    typealias Bindings = Parameters<String, UserNid, Int64>

    /// The SQL.
    var sql: StaticString { "INSERT INTO deferred_recipient (session_id, user_nid, from_index) VALUES (?, ?, ?)" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Removes one deferred recipient.
private enum DeferredDelete: StoreStatement {
    /// One user of a session.
    case one

    /// Session and user.
    typealias Bindings = Parameters<String, UserNid>

    /// The SQL.
    var sql: StaticString { "DELETE FROM deferred_recipient WHERE session_id = ? AND user_nid = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Removes every deferred recipient of a session.
private enum DeferredSessionDelete: StoreStatement {
    /// Every row.
    case all

    /// The session ID.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "DELETE FROM deferred_recipient WHERE session_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
