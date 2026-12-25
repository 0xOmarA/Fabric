package import FabricCore
internal import FabricStore
internal import FabricSync
internal import Foundation

/// The people the replies bar shows under a thread root (DESIGN.md C53, Slack's facepile): up to three repliers, the
/// most recent first, the time of the latest reply and whether replies are unread, read in the snapshot of the root's row
/// so the bar follows sync with the count. Replies from blocked senders are left out, as the count leaves them out (DC 9.9).
nonisolated package struct ThreadRepliers: Sendable, Hashable {
    /// Up to three repliers, the one who replied last first.
    package let repliers: [ThreadReplier]
    /// `origin_server_ts` of the latest reply, display only.
    package let latest: ServerInstant
    /// Whether the thread has replies the user has not read.
    package let unread: ThreadUnreadMark

    /// Repliers from their parts.
    package init(repliers: [ThreadReplier], latest: ServerInstant, unread: ThreadUnreadMark = .read) {
        self.repliers = repliers
        self.latest = latest
        self.unread = unread
    }

    /// The most repliers the bar shows.
    package static let shownLimit = 3
}

/// One replier of a thread.
nonisolated package struct ThreadReplier: Sendable, Hashable {
    package let user: UserId
    /// Their name in the room, when the member is named.
    package let name: UserText?
    /// Their picture in the room, which the bar's face shows once decoded (C28).
    package let avatar: MxcUri?

    package init(user: UserId, name: UserText?, avatar: MxcUri? = nil) {
        self.user = user
        self.name = name
        self.avatar = avatar
    }
}

/// Reads a root's repliers.
extension RoomNames {
    /// The repliers of the root `root` (its event integer) in `room`, named as the row names them; nil when the root has
    /// no valid reply from a sender who is not blocked.
    nonisolated func repliers(of root: Int64, latest: EventId, snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> ThreadRepliers?
    {
        let rows = try snapshot.query(threadRepliersQuery, Parameters(root, Int64(ThreadRepliers.shownLimit), latest.rawValue))
        guard let first = rows.first else {
            return nil
        }
        var repliers: [ThreadReplier] = []
        for row in rows {
            let name = try displayName(of: row.sender, in: snapshot)
            repliers.append(ThreadReplier(user: row.sender, name: name, avatar: try avatar(of: row.sender, snapshot: snapshot)))
        }
        return ThreadRepliers(repliers: repliers, latest: first.latest, unread: try ThreadUnreadRead.mark(of: root, in: room, snapshot: snapshot))
    }
}

/// The count already resolved the latest visible reply after filtering blocked
/// senders. Use that very event for the time and leading portrait. Backfill can
/// write older replies in later commits, so rank the rest by timeline position.
/// Runs per thread root of a timeline update.
/// The repliers of one root.
/// Binds the root, the maximum number of people and the latest visible reply.
nonisolated private let threadRepliersQuery: some StoreQuery<Parameters<Int64, Int64, String>, ThreadReplierRow> = SyncModule.query(
    """
    SELECT ur.user_id, latest.origin_ts
    FROM event_relation AS r
    JOIN event AS latest ON latest.event_nid = (SELECT event_nid FROM event_ref WHERE event_id = ?3)
    JOIN event AS e ON e.event_nid = r.relating_nid
    JOIN user_ref AS ur ON ur.user_nid = r.sender_nid
    LEFT JOIN timeline_item AS i ON i.event_nid = r.relating_nid
    LEFT JOIN timeline_sequence AS s ON s.sequence_id = i.sequence_id
    WHERE r.target_nid = ?1 AND r.rel_type = 3 AND r.validity = 1
      AND r.room_nid = latest.room_nid
      AND NOT EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = r.sender_nid)
    GROUP BY r.sender_nid
    ORDER BY MAX(r.relating_nid = latest.event_nid) DESC,
             MAX(CASE WHEN s.role = 1 THEN i.order_key END) DESC,
             MAX(e.first_commit) DESC, MAX(r.relating_nid) DESC
    LIMIT ?2
    """
)

/// One replier's row.
nonisolated struct ThreadReplierRow: SQLRowDecodable, Sendable {
    let sender: UserId
    /// The thread's latest visible reply time.
    let latest: ServerInstant

    /// Decodes the sender and latest visible reply time.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let sender = try? UserId(try row.text(0)) else {
            throw row.failure(0, .outOfRange)
        }
        self.sender = sender
        latest = ServerInstant(milliseconds: try row.int64(1))
    }
}

/// The replies bar's words for the latest reply's time (DESIGN.md C53): "Oct 28 at 9:46 AM", in the user's locale,
/// calendar and time zone. The timeline has no presentation wall clock, so the bar names the day by its date rather than
/// "today" or "yesterday".
nonisolated package enum LastReplyText {
    /// The day and time of `instant` as `formatter` formats them.
    package static func moment(of instant: ServerInstant, formatter: TimeFormatter) -> (day: String, time: String) {
        let date = TimeFormatter.date(of: instant)
        let style = Date.FormatStyle(locale: formatter.locale, calendar: formatter.calendar, timeZone: formatter.calendar.timeZone)
        return (date.formatted(style.month(.abbreviated).day()), formatter.time(of: instant))
    }
}
