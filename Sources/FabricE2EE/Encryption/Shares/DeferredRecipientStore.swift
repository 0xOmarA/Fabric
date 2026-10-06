package import FabricCore
package import FabricStore

/// The repository of `deferred_recipient` (EI 1.5, 1.17): the users of an outbound session whose device list had
/// not arrived when the bounded wait expired. Each got one `m.no_olm` notice to all its devices; when its list
/// arrives, its devices get shares from the index recorded here, and the row goes.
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
    }

    /// Removes a deferred recipient once its devices have shares, or once it is no longer a recipient.
    package static func delete(
        user: UserNid, session: MegolmSessionId, room: RoomId, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(DeferredDelete.one, Parameters(session.rawValue, user), effect: .changes([.outgoing: [.room(room)]]))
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
