package import FabricCore
internal import FabricNotify
internal import FabricPresentation
package import FabricRuntime
package import FabricStore
internal import FabricSync
internal import FabricUI
package import Foundation

/// What the Dock reads of one account's store, in one reader snapshot (PN 1.11.2, DESIGN.md 3.28): the badge's rooms,
/// the conversations with highlight records (the stored history's highlight kind, never a record that only notifies;
/// decision 16, answer 17), the conversations whose send queue holds a blocked or failed message (3.11's red phases,
/// the fact the row's failed preview reads), and the account's own display name.
///
/// ```swift
/// let read = try await DockReads.read(user: me, account: key, readers: pool, locale: locale)
/// ```
nonisolated package enum DockReads {
    /// One snapshot of `readers`' store.
    package static func read(user: UserId, account: AccountKey, readers: ReaderPool, locale: Locale) async throws(StoreFailure) -> DockAccountRead {
        let limit = try DockMenuContent.pageRows.limit()
        return try await readers.read { snapshot throws(StoreFailure) -> DockAccountRead in
            let rows = try snapshot.query(DockBadgeQuery.rooms, NoBindings())
            let hidden = try NotificationRulesReading.roomsWithAlertsHidden(rows.compactMap(\.joinedRoom), account: user, in: snapshot)
            let badge = rows.map { $0.room(alertsHidden: hidden) }
            let mentions = try NotificationHistory.conversationsWithHighlights(limit: limit, in: snapshot).map { conversation throws(StoreFailure) in
                DockConversation(
                    account: account, room: conversation.room, name: try name(of: conversation.room, locale: locale, in: snapshot),
                    recency: conversation.latest.milliseconds)
            }
            let failed = try snapshot.query(DockUndeliveredQuery.newest, DockUndeliveredQuery.bindings(limit: limit))
            let undelivered = try failed.map { row throws(StoreFailure) in
                DockConversation(account: account, room: row.room, name: try name(of: row.room, locale: locale, in: snapshot), recency: row.position)
            }
            let own: String? =
                switch try StoredMemberNames.displayName(of: user, in: snapshot) {
                case .named(let text): RoomListText.title(.plain(text), locale: locale)
                case .unnamed: nil
                }
            return DockAccountRead(name: own, badge: badge, mentions: mentions, undelivered: undelivered)
        }.value
    }

    /// The oldest message of `room` that is blocked or failed, in queue order: the one holding back any queued behind
    /// it (DESIGN.md 3.28.2, failure catalogue C54), with the timeline its row shows in. Absent when no message is
    /// (only a reaction or an edit failed, which has no row of its own, or nothing is left to deliver).
    package static func oldestUndelivered(in room: RoomId, readers: ReaderPool) async throws(StoreFailure) -> DockUndeliveredMessage? {
        try await readers.read { snapshot throws(StoreFailure) -> DockUndeliveredMessage? in
            if let message = try snapshot.query(DockOldestUndeliveredQuery.oldest, DockOldestUndeliveredQuery.bindings(room)).first?.message {
                return message
            }
            // No message of its own: a held reaction, edit or deletion shows on the message it belongs to.
            return try OutgoingHeld.relations(in: room, in: snapshot).keys.sorted { $0.rawValue < $1.rawValue }.first
                .map { DockUndeliveredMessage(target: .event($0), thread: .main) }
        }.value
    }

    /// The name the list shows for `room`, or its ID while it has no summary.
    static func name(of room: RoomId, locale: Locale, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> String {
        guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) else {
            return room.rawValue
        }
        return RoomListText.title(RoomTitle(summary.displayName, locale: locale), locale: locale)
    }
}

/// One account's Dock reads.
nonisolated package struct DockAccountRead: Sendable, Equatable {
    /// The account's own display name, if its member events state one.
    package let name: String?
    /// Every listed room as the badge reads it.
    package let badge: [BadgeRoom]
    /// Up to five conversations with highlight records, newest highlight first.
    package let mentions: [DockConversation]
    /// Up to five conversations holding a message that was not delivered, newest failure first.
    package let undelivered: [DockConversation]
}

/// The badge's rooms: each listed room's section and the user's own membership, its room-total notify and highlight
/// counts, whether the list holds it after a removal or a ban, whether it is a direct chat, whether the user marked it
/// unread, and its room ID, by which the account's push rules say whether its alerts are hidden. It reads the room
/// list's own rows, the rows the window's badges come from. The list's invitations section also holds the user's own
/// knocks (DC 10.5), which are no invite: only pending invites count.
nonisolated enum DockBadgeQuery: StoreQuery {
    /// Every listed room.
    case rooms

    /// None.
    typealias Bindings = NoBindings
    /// One room.
    typealias Row = DockBadgeRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT e.section, m.own_membership, u.notify, u.highlight, h.kind, s.directness, u.marked_unread, r.room_id
        FROM room_list_entry AS e
        JOIN room_meta AS m ON m.room_nid = e.room_nid
        JOIN room_ref AS r ON r.room_nid = e.room_nid
        LEFT JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
        LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
        LEFT JOIN room_summary AS s ON s.room_nid = e.room_nid
        """
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }
}

/// One room of `DockBadgeQuery`.
nonisolated struct DockBadgeRow: Sendable, SQLRowDecodable {
    /// The room as its row reads, before its alerts are known.
    let standing: DockBadgeStanding
    /// The room's ID.
    let roomId: RoomId

    /// Decodes one row: an invite counts (the list leaves out invites from ignored users), a knock and a held room
    /// never, and a joined room by its room-total counts once the counts projection wrote them; a room in the server
    /// notices section is a direct chat, as the DMs view lists it.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let section = try row.code(ListSection.self, 0)
        let membership = try row.code(OwnMembership.self, 1)
        let notify = try row.optionalInt64(2)
        let highlight = try row.optionalInt64(3)
        let held = try row.optionalInt64(4) != nil
        let direct = try row.optionalInt64(5) == Directness.direct.rawValue || section == .serverNotices
        let marked = try row.optionalInt64(6) == MarkedUnread.yes.rawValue
        let text = try row.text(7)
        do {
            roomId = try RoomId(text)
        } catch {
            throw row.failure(7, .outOfRange)
        }
        switch (section, held, notify, highlight) {
        case (_, true, _, _): standing = .other
        case (.invites, false, _, _): standing = membership == .invited ? .invited : .other
        case (_, false, let notify?, let highlight?):
            standing = .joined(
                notifications: .exact(Int(clamping: notify)), highlights: .exact(Int(clamping: highlight)), conversation: direct ? .direct : .group,
                marked: marked ? .markedUnread : .notMarked)
        default: standing = .other
        }
    }

    /// The room's ID when it is a joined room whose alerts matter.
    var joinedRoom: RoomId? {
        guard case .joined = standing else {
            return nil
        }
        return roomId
    }

    /// The room as the badge counts it, its alerts hidden when `alertsHidden` holds it.
    func room(alertsHidden: Set<RoomId>) -> BadgeRoom {
        switch standing {
        case .other: .other
        case .invited: .invited(.notIgnored)
        case .joined(let notifications, let highlights, let conversation, let marked):
            .joined(
                JoinedBadgeRoom(
                    notifications: notifications, highlights: highlights, conversation: conversation,
                    alerts: alertsHidden.contains(roomId) ? .hidden : .shown, marked: marked))
        }
    }
}

/// A badge row's room before its alerts are read.
nonisolated enum DockBadgeStanding: Sendable, Equatable {
    /// A pending invite.
    case invited
    /// A joined room with its counts.
    case joined(notifications: UnreadCount, highlights: UnreadCount, conversation: BadgeConversation, marked: BadgeMark)
    /// Never counted.
    case other
}

/// The conversations whose summary says a message is blocked or failed (`send_queue` 3), newest failure first by the
/// commit that created the newest such message. The order counts the items `SendQueueQuery` counts for the red state:
/// never an in-room verification item (kind 11), whose flow is what the user sees, nor a refused redaction (kind 5,
/// failed), which the window's alert reports; either would otherwise move its conversation up as a new failure.
nonisolated enum DockUndeliveredQuery: StoreQuery {
    /// The newest first, at most a count.
    case newest

    /// The blocked and failed phase codes and the limit.
    typealias Bindings = Parameters<Int64, Int64, Int64>
    /// One conversation.
    typealias Row = DockUndeliveredRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.room_id, max(o.created_commit) AS newest
        FROM room_summary AS s
        JOIN outgoing AS o ON o.room_nid = s.room_nid AND o.kind <> 11
             AND ((o.phase IN (?1, ?2) AND NOT (o.kind = 5 AND o.phase = ?2)) OR EXISTS (SELECT 1 FROM intent AS i WHERE i.intent_id = o.intent_id AND i.state = 3 AND i.park_reason = '["noConnection"]'))
        JOIN room_ref AS r ON r.room_nid = s.room_nid
        WHERE s.send_queue = 3
        GROUP BY s.room_nid
        ORDER BY newest DESC
        LIMIT ?3
        """
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }

    /// The bindings for at most `limit` conversations: `OutgoingPhase`'s blocked (6) and failed (7).
    static func bindings(limit: PageLimit) -> Bindings {
        Parameters(6, 7, Int64(limit.value))
    }
}

/// One conversation of `DockUndeliveredQuery`.
nonisolated struct DockUndeliveredRow: Sendable, SQLRowDecodable {
    /// The room.
    let room: RoomId
    /// The commit that created its newest blocked or failed message.
    let position: Int64

    /// Decodes one row.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let text = try row.text(0)
        do {
            room = try RoomId(text)
        } catch {
            throw row.failure(0, .outOfRange)
        }
        position = try row.int64(1)
    }
}

/// A message the Dock's Not Delivered item scrolls to.
nonisolated package struct DockUndeliveredMessage: Sendable, Equatable {
    /// The row that shows the red state.
    package let target: DockUndeliveredTarget
    /// The timeline the row shows in: the main timeline, or the thread the message was sent into.
    package let thread: ThreadSelection

    /// A message from its parts.
    package init(target: DockUndeliveredTarget, thread: ThreadSelection) {
        self.target = target
        self.thread = thread
    }
}

/// A room's oldest blocked, failed or held message, in queue order (`lane_seq`): the kinds that show an echo row
/// (messages, media, stickers, polls and locations), with the thread root's event ID when it was sent into a thread.
nonisolated enum DockOldestUndeliveredQuery: StoreQuery {
    /// The oldest.
    case oldest

    /// The room ID and the blocked and failed phase codes.
    typealias Bindings = Parameters<String, Int64, Int64>
    /// The message.
    typealias Row = DockOldestUndeliveredRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT o.txn_id, t.event_id
        FROM room_ref AS r
        JOIN outgoing AS o ON o.room_nid = r.room_nid AND o.kind IN (1, 2, 6, 7, 10) AND (o.phase IN (?2, ?3) OR EXISTS (SELECT 1 FROM intent AS i WHERE i.intent_id = o.intent_id AND i.state = 3 AND i.park_reason = '["noConnection"]'))
        LEFT JOIN event_ref AS t ON t.event_nid = o.thread_root_nid
        WHERE r.room_id = ?1
        ORDER BY o.lane_seq
        LIMIT 1
        """
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }

    /// The bindings for `room`: `OutgoingPhase`'s blocked (6) and failed (7).
    static func bindings(_ room: RoomId) -> Bindings {
        Parameters(room.rawValue, 6, 7)
    }
}

/// One message of `DockOldestUndeliveredQuery`.
nonisolated struct DockOldestUndeliveredRow: Sendable, SQLRowDecodable {
    /// The message.
    let message: DockUndeliveredMessage

    /// Decodes one row.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let text = try row.text(0)
        let root = try row.optionalText(1)
        let transaction: TransactionId
        do {
            transaction = try TransactionId(text)
        } catch {
            throw row.failure(0, .outOfRange)
        }
        let thread: ThreadSelection
        if let root {
            do {
                thread = .thread(root: try EventId(root))
            } catch {
                throw row.failure(1, .outOfRange)
            }
        } else {
            thread = .main
        }
        message = DockUndeliveredMessage(target: .item(transaction), thread: thread)
    }
}

/// The row the Dock's Not Delivered item scrolls to.
nonisolated package enum DockUndeliveredTarget: Sendable, Equatable {
    /// An unsent message's own row, by its transaction.
    case item(TransactionId)
    /// The message whose held reaction, edit or deletion its row shows.
    case event(EventId)
}
