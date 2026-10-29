package import FabricCore
package import FabricStore

/// Who has read the account's newest own message (DESIGN C8 status line, C22 readers popover; spec `receipts.md`):
/// the other users whose `m.read` receipt in the scope resolves at or after the message.
///
/// Other users' receipts are stored by `ReceiptIngest` (one row per user, type and thread, `resolved_key` never falling).
/// A receipt counts for the main timeline when it is unthreaded or `main`, and for thread R when it is unthreaded or of
/// R: a `main` receipt never marks a thread reply read. `m.read.private` is only ever the account's own, and the own
/// user and ignored users never count. The newest own message is the newest event of the scope that the account sent
/// as `m.room.message`, `m.room.encrypted` or `m.sticker` (a reaction or a state change carries no status line).
///
/// ```swift
/// if case .readers(let readers) = try OwnMessageReaders.read(room: nid, scope: .main, account: me, in: snapshot) { show(readers) }
/// ```
package enum OwnMessageReaders {
    /// The readers of the newest own message of `scope` in `room`.
    package static func read(room: RoomNid, scope: TimelineScope, account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> OwnMessageReadersRead
    {
        guard case .interned(let own) = try snapshot.lookup(account), let main = try snapshot.query(MainSequenceQuery.ofRoom, room).first?.sequence
        else {
            return .noOwnMessage
        }
        let newest: NewestEventRow?
        let thread: ReceiptScope
        switch scope {
        case .main:
            newest = try snapshot.query(NewestOwnMainMessageQuery.ofSequence, Parameters(main, own)).first
            thread = .main
        case .thread(let root):
            newest = try snapshot.query(NewestOwnThreadMessageQuery.ofThread, Parameters(main, own, root)).first
            thread = .thread(root: root)
        }
        guard let newest, case .interned(let event) = try snapshot.identifier(of: newest.event) else {
            return .noOwnMessage
        }
        let readers = try snapshot.query(
            OthersReadReceiptsQuery.atOrAfter,
            Parameters(room, own, newest.key.bytes, ReceiptScope.unthreaded.code, thread.code, thread.rootValue)
        ).map(\.reader)
        let present = try snapshot.query(PresentMemberCountQuery.ofRoom, room).first ?? 0
        return .readers(OwnMessageReadersList(event: event, readers: readers, room: present == 2 ? .oneToOne : .group))
    }
}

/// The readers of the newest own message, or why there are none to show.
package enum OwnMessageReadersRead: Sendable, Equatable {
    /// The scope holds no own message.
    case noOwnMessage
    /// The newest own message and who read it.
    case readers(OwnMessageReadersList)
}

/// The newest own message of a scope and its readers.
package struct OwnMessageReadersList: Sendable, Equatable {
    /// The message.
    package let event: EventId
    /// Its readers, newest receipt first.
    package let readers: [MessageReader]
    /// Whether the room has two present members (the status line then says when the one reader read it).
    package let room: ReaderRoomSize
}

/// Whether a room is a conversation between two people.
package enum ReaderRoomSize: Sendable, Equatable {
    /// Two present members, the account's user included.
    case oneToOne
    /// Any other number.
    case group
}

/// One user whose receipt covers the message.
package struct MessageReader: Sendable, Equatable {
    /// The user.
    package let user: UserId
    /// The receipt's `ts`, when it carried a valid one.
    package let readAt: ServerInstant?

    /// A reader from its parts.
    package init(user: UserId, readAt: ServerInstant?) {
        self.user = user
        self.readAt = readAt
    }
}

/// The newest own message of the main timeline: events not assigned to a thread as replies.
enum NewestOwnMainMessageQuery: StoreQuery {
    /// By main sequence and the account's user.
    case ofSequence

    /// The main sequence and the account's user.
    typealias Bindings = Parameters<SequenceID, UserNid>
    /// The event and its key.
    typealias Row = NewestEventRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT ti.event_nid, ti.order_key FROM timeline_item AS ti JOIN event AS e ON e.event_nid = ti.event_nid
        LEFT JOIN event_thread AS et ON et.event_nid = ti.event_nid
        WHERE ti.sequence_id = ?1 AND ti.kind = 1 AND e.sender_nid = ?2 AND e.state_key IS NULL
          AND e.type IN ('m.room.message', 'm.room.encrypted', 'm.sticker') AND (et.thread IS NULL OR et.thread <> 2)
        ORDER BY ti.order_key DESC LIMIT 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The newest own reply of one thread placed in main.
enum NewestOwnThreadMessageQuery: StoreQuery {
    /// By main sequence, the account's user and the root.
    case ofThread

    /// The main sequence, the account's user and the thread's root.
    typealias Bindings = Parameters<SequenceID, UserNid, EventNid>
    /// The event and its key.
    typealias Row = NewestEventRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT ti.event_nid, ti.order_key FROM event_thread AS et JOIN timeline_item AS ti ON ti.event_nid = et.event_nid
        JOIN event AS e ON e.event_nid = et.event_nid
        WHERE ti.sequence_id = ?1 AND e.sender_nid = ?2 AND et.root_nid = ?3 AND et.thread = 2 AND e.state_key IS NULL
          AND e.type IN ('m.room.message', 'm.room.encrypted', 'm.sticker')
        ORDER BY ti.order_key DESC LIMIT 1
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
        SELECT u.user_id, r.receipt_ts, MAX(r.resolved_key) FROM receipt AS r JOIN user_ref AS u ON u.user_nid = r.user_nid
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

    /// Decodes `user_id, receipt_ts`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let user: UserId
        do {
            user = try UserId(try row.text(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
        reader = MessageReader(user: user, readAt: try row.optionalInt64(1).map { ServerInstant(milliseconds: $0) })
    }
}

/// The present (joined or invited) members of a room, the account's user included.
enum PresentMemberCountQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT present FROM room_member_count WHERE room_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
