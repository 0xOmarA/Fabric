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
    /// The replier.
    package let user: UserId
    /// Their name in the room, when the member is named.
    package let name: UserText?
    /// Their picture in the room, which the bar's face shows once decoded (C28).
    package let avatar: MxcUri?

    /// A replier from its parts.
    package init(user: UserId, name: UserText?, avatar: MxcUri? = nil) {
        self.user = user
        self.name = name
        self.avatar = avatar
    }
}

/// Reads a root's repliers.
nonisolated enum ThreadRepliersRead {
    /// The repliers of the root `root` (its event integer) in `room`, named as `names` names them; nil when the root has
    /// no valid reply from a sender who is not blocked.
    static func repliers(of root: Int64, in room: RoomId, names: inout SenderNames, snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> ThreadRepliers?
    {
        let rows = try snapshot.query(ThreadRepliersQuery.ofRoot, Parameters(root, Int64(ThreadRepliers.shownLimit)))
        guard let first = rows.first else {
            return nil
        }
        var repliers: [ThreadReplier] = []
        for row in rows {
            let name: UserText? =
                switch try names.name(of: row.sender, in: room, snapshot: snapshot) {
                case .named(let named): named
                case .notNamed: nil
                }
            repliers.append(ThreadReplier(user: row.sender, name: name, avatar: try names.avatar(of: row.sender, in: room, snapshot: snapshot)))
        }
        return ThreadRepliers(repliers: repliers, latest: first.latest, unread: try ThreadUnreadRead.mark(of: root, in: room, snapshot: snapshot))
    }
}

/// A root's repliers, each with the time of their latest reply, the latest first: the replies the count folds, valid and
/// in the root's home (a relation row of another room can still say valid until that room is recomputed, as
/// `ShownThreadReplyQuery` says), from senders the account has not blocked.
nonisolated enum ThreadRepliersQuery: StoreQuery {
    /// The repliers of one root.
    case ofRoot

    /// The root's event integer and how many repliers to read.
    typealias Bindings = Parameters<Int64, Int64>
    /// One replier.
    typealias Row = ThreadReplierRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT ur.user_id, MAX(e.origin_ts) AS latest_ts, MAX(e.first_commit) AS latest_commit
        FROM event_relation AS r
        JOIN event AS e ON e.event_nid = r.relating_nid
        JOIN user_ref AS ur ON ur.user_nid = r.sender_nid
        WHERE r.target_nid = ?1 AND r.rel_type = 3 AND r.validity = 1
          AND r.room_nid = (
            SELECT coalesce(he.room_nid, hf.room_nid) FROM event_ref AS hf LEFT JOIN event AS he ON he.event_nid = hf.event_nid
            WHERE hf.event_nid = ?1)
          AND NOT EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = r.sender_nid)
        GROUP BY r.sender_nid
        ORDER BY latest_commit DESC, latest_ts DESC
        LIMIT ?2
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per thread root of a timeline update.
    var heat: StatementHeat { .hot }
}

/// One replier's row.
nonisolated struct ThreadReplierRow: SQLRowDecodable, Sendable {
    /// The replier.
    let sender: UserId
    /// Their latest reply's `origin_server_ts`.
    let latest: ServerInstant

    /// Decodes `user_id, latest_ts, latest_commit`.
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
