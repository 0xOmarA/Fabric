internal import FabricCore
internal import FabricStore

/// Whether a thread has replies the user has not read and should hear of (DC 11.3, the spec's threaded read receipts
/// and `unread_thread_notifications`; the owner's report R18): what the replies bar under its root ("3 new replies")
/// and its row in the thread list show, read from the thread's own `room_unread` row, which the unread projection
/// writes and an own receipt in the thread clears. Only a thread the user follows (they wrote its root or replied in
/// it) or one with an unread reply that mentions them has unread replies to show; replies in any other thread count
/// nowhere (`RoomTotal`).
nonisolated package enum ThreadUnreadMark: Sendable, Hashable {
    /// Every reply is read, or the user does not follow the thread.
    case read
    /// This many replies the user has not read, in a thread they follow.
    case unread(Int)
    /// This many unread replies, one of them highlighting the user (a mention, a keyword).
    case mentioned(Int)

    /// The number of unread replies; 0 when read.
    package var count: Int {
        switch self {
        case .read: 0
        case .unread(let count), .mentioned(let count): count
        }
    }

    /// Whether one of the unread replies mentions the user.
    package var mentions: Bool {
        if case .mentioned = self { true } else { false }
    }
}

/// Reads a thread's unread mark.
nonisolated enum ThreadUnreadRead {
    /// The mark of the thread rooted at `root` (its event integer) in the room `room` (its room integer).
    static func mark(of root: Int64, inRoom room: Int64, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ThreadUnreadMark {
        guard let row = try snapshot.query(ThreadUnreadQuery.ofThread, Parameters(room, root)).first else {
            return .read
        }
        if row.highlight > 0 {
            return .mentioned(Int(clamping: row.unread))
        }
        return row.unread > 0 && row.participated == 2 ? .unread(Int(clamping: row.unread)) : .read
    }

    /// How many of the thread's replies rooted at `root` (its event integer) in the room `room` (its room integer) the
    /// user has not read: the count its card's New line stands above (DESIGN.md C54).
    static func count(of root: Int64, inRoom room: Int64, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int64 {
        try snapshot.query(ThreadUnreadQuery.ofThread, Parameters(room, root)).first?.unread ?? 0
    }

    /// The mark of the thread rooted at `root` in `room`; read for a room the store has not seen.
    static func mark(of root: Int64, in room: RoomId, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ThreadUnreadMark {
        guard case .interned(let nid) = try snapshot.lookup(room) else {
            return .read
        }
        return try mark(of: root, inRoom: nid.value, snapshot: snapshot)
    }
}

/// One thread's counts in `room_unread` (`thread = 3`, the thread scope).
nonisolated enum ThreadUnreadQuery: StoreQuery {
    /// The counts of one thread.
    case ofThread

    /// The room's integer and the root's event integer.
    typealias Bindings = Parameters<Int64, Int64>
    /// The counts.
    typealias Row = ThreadUnreadRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT u.unread, u.highlight, COALESCE(s.participated, 1)
        FROM room_unread AS u LEFT JOIN thread_summary AS s ON s.root_nid = u.root_nid
        WHERE u.room_nid = ?1 AND u.thread = 3 AND u.root_nid = ?2
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per thread root of a timeline update and per thread of the thread list.
    var heat: StatementHeat { .hot }
}

/// One thread's counts.
nonisolated struct ThreadUnreadRow: SQLRowDecodable, Sendable {
    /// Unread replies.
    let unread: Int64
    /// Unread replies that highlight.
    let highlight: Int64
    /// The thread summary's `participated`: 2 (`Participation.yes`) when the user wrote the root or a reply.
    let participated: Int64

    /// Decodes `unread, highlight, participated`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        unread = try row.int64(0)
        highlight = try row.int64(1)
        participated = try row.int64(2)
    }
}
