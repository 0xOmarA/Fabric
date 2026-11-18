package import FabricCore
package import FabricStore

/// Who has read a message (owner 2026-11-08: the Seen by row of the More actions menu; spec `receipts.md`): the other
/// users whose `m.read` receipt in the message's timeline resolves at or after it.
///
/// Other users' receipts are stored by `ReceiptIngest` (one row per user, type and thread, `resolved_key` never falling),
/// resolved against the room's live sequence. A thread reply the live sequence does not hold (one the thread's own
/// pagination loaded, DC 8.5) is placed by the thread's order instead: a receipt counts when its event holds a slot of
/// that thread at or after the reply's, and an unthreaded receipt on an event outside the thread counts when that event
/// was sent at or after the reply. A receipt counts for the main timeline when it is unthreaded or `main`,
/// and for thread R when it is unthreaded or of R: a `main` receipt never marks a thread reply read, and on a server
/// without threaded receipts every receipt is unthreaded, so a thread's replies count the main ones there with no switch.
/// `m.read.private` is never shared by the server, so only the account's own is stored and none counts; the own user and
/// ignored users never count.
///
/// ```swift
/// if case .readers(let readers) = try MessageReaders.read(event: nid, room: room, scope: .main, account: me, in: snapshot) { list(readers) }
/// ```
package enum MessageReaders {
    /// The readers of `event` in `scope` of `room`, newest receipt first; `.notPlaced` when neither the room's live
    /// sequence nor, in a thread's scope, that thread's order holds the event, so no receipt can be compared with it.
    package static func read(event: EventNid, room: RoomNid, scope: TimelineScope, account: UserId, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> MessageReadersRead
    {
        let thread: ReceiptScope =
            switch scope {
            case .main: .main
            case .thread(let root): .thread(root: root)
            }
        if let main = try snapshot.query(MainSequenceQuery.ofRoom, room).first?.sequence,
            let key = try snapshot.query(EventMainKeyQuery.inSequence, Parameters(event, main)).first
        {
            guard case .interned(let own) = try snapshot.lookup(account) else {
                return .readers([])
            }
            let readers = try snapshot.query(
                OthersReadReceiptsQuery.atOrAfter, Parameters(room, own, key.bytes, ReceiptScope.unthreaded.code, thread.code, thread.rootValue)
            ).map(\.reader)
            return .readers(readers)
        }
        guard case .thread(let root) = scope, let key = try snapshot.query(ThreadReplyKeyQuery.inThread, Parameters(event, root)).first else {
            return .notPlaced
        }
        guard case .interned(let own) = try snapshot.lookup(account) else {
            return .readers([])
        }
        let readers = try snapshot.query(
            OthersThreadReadReceiptsQuery.atOrAfter, Parameters(room, own, key.bytes, ReceiptScope.unthreaded.code, thread.code, root.value, event)
        ).map(\.reader)
        return .readers(readers)
    }
}

/// The readers of a message, or why none can be named.
package enum MessageReadersRead: Sendable, Equatable {
    /// The room's live sequence does not hold the message (an older window loaded apart from it, or not stored).
    case notPlaced
    /// Who read it, newest receipt first; empty when nobody has.
    case readers([MessageReader])
}

/// One user whose receipt covers the message.
package struct MessageReader: Sendable, Equatable {
    /// The user.
    package let user: UserId
    /// The receipt's `ts`, when it carried a valid one. The server keeps one receipt per person and timeline, their
    /// newest, so this is when they read up to where their receipt now stands: at the message (`atMessage`), or a later
    /// one, which says they had read this one by then, not when.
    package let readAt: ServerInstant?
    /// Whether the receipt stands on the message itself rather than on a later one.
    package let atMessage: Bool

    /// A reader from its parts.
    package init(user: UserId, readAt: ServerInstant?, atMessage: Bool = false) {
        self.user = user
        self.readAt = readAt
        self.atMessage = atMessage
    }
}

/// An event's key in a sequence: where the room's live sequence places it, which receipts are resolved against.
enum EventMainKeyQuery: StoreQuery {
    /// By event and sequence.
    case inSequence

    /// The event and the sequence.
    typealias Bindings = Parameters<EventNid, SequenceID>
    /// The key.
    typealias Row = OrderKey

    /// The SQL.
    var sql: StaticString {
        "SELECT order_key FROM timeline_item WHERE event_nid = ?1 AND sequence_id = ?2"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A reply's slot in its thread's order (`thread_item`), which a reply the room's live sequence does not hold is
/// compared by.
enum ThreadReplyKeyQuery: StoreQuery {
    /// By event and root.
    case inThread

    /// The event and the thread's root.
    typealias Bindings = Parameters<EventNid, EventNid>
    /// The key.
    typealias Row = OrderKey

    /// The SQL; the unique event index answers it.
    var sql: StaticString {
        "SELECT order_key FROM thread_item WHERE event_nid = ?1 AND root_nid = ?2"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Other users' `m.read` receipts that cover a thread reply the room's live sequence does not hold, one per user (the
/// user's greatest slot of the thread, else their newest), newest receipt first, without the account's user or ignored
/// users. A receipt counts when its event holds a slot of the thread at or after the reply's and the receipt is
/// unthreaded or of that thread. An unthreaded receipt whose event lies outside the thread (a main-timeline message: on
/// a server without threaded receipts every receipt is one, usually on the newest main message) has no slot to compare,
/// so it counts when its event was sent at or after the reply: an unthreaded receipt marks everything before its event
/// read, in every thread (`receipts.md`).
enum OthersThreadReadReceiptsQuery: StoreQuery {
    /// At or after the key.
    case atOrAfter

    /// Room, the account's user, the key, the unthreaded code, the thread's code and root, then the reply.
    typealias Bindings = Parameters<RoomNid, UserNid, [UInt8], ReceiptThread, ReceiptThread, Int64, EventNid>
    /// One reader.
    typealias Row = MessageReaderRow

    /// The SQL; `receipt_ts` is the column of the row with the greatest slot (SQLite's bare column with `MAX`; a user
    /// whose only covering receipts sit outside the thread has no slot, and their one row is taken).
    var sql: StaticString {
        """
        SELECT u.user_id, r.receipt_ts, MAX(t.order_key) = ?3 FROM receipt AS r JOIN user_ref AS u ON u.user_nid = r.user_nid
          LEFT JOIN thread_item AS t ON t.event_nid = r.event_nid AND t.root_nid = ?6
          LEFT JOIN event AS e ON e.event_nid = r.event_nid
        WHERE r.room_nid = ?1 AND r.raw_type = 'm.read' AND r.user_nid <> ?2
          AND ((t.order_key IS NOT NULL AND t.order_key >= ?3 AND (r.thread = ?4 OR (r.thread = ?5 AND r.thread_root_nid = ?6)))
            OR (t.order_key IS NULL AND r.thread = ?4 AND e.origin_ts >= (SELECT origin_ts FROM event WHERE event_nid = ?7)))
          AND r.user_nid NOT IN (SELECT user_nid FROM ignored_user)
        GROUP BY r.user_nid ORDER BY r.receipt_ts DESC, u.user_id
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Other users' `m.read` receipts of a scope that resolve at or after a key, one per user (the user's greatest), newest
/// receipt first, without the account's user or ignored users.
enum OthersReadReceiptsQuery: StoreQuery {
    /// At or after the key.
    case atOrAfter

    /// Room, the account's user, the key, the unthreaded code, then the scope's code and root.
    typealias Bindings = Parameters<RoomNid, UserNid, [UInt8], ReceiptThread, ReceiptThread, Int64>
    /// One reader.
    typealias Row = MessageReaderRow

    /// The SQL; `receipt_ts` is the column of the row with the greatest key (SQLite's bare column with `MAX`).
    var sql: StaticString {
        """
        SELECT u.user_id, r.receipt_ts, MAX(r.resolved_key) = ?3 FROM receipt AS r JOIN user_ref AS u ON u.user_nid = r.user_nid
        WHERE r.room_nid = ?1 AND r.raw_type = 'm.read' AND r.user_nid <> ?2 AND r.resolved_key >= ?3
          AND (r.thread = ?4 OR (r.thread = ?5 AND r.thread_root_nid = ?6))
          AND r.user_nid NOT IN (SELECT user_nid FROM ignored_user)
        GROUP BY r.user_nid ORDER BY r.receipt_ts DESC, u.user_id
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One reader row.
struct MessageReaderRow: Sendable, SQLRowDecodable {
    /// The reader.
    let reader: MessageReader

    /// Decodes `user_id, receipt_ts`, and whether the greatest key is the message's own (NULL, for a receipt outside a
    /// thread's slots, is not).
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let user: UserId
        do {
            user = try UserId(try row.text(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
        reader = MessageReader(
            user: user, readAt: try row.optionalInt64(1).map { ServerInstant(milliseconds: $0) }, atMessage: try row.optionalInt64(2) == 1)
    }
}
