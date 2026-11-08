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
            let badge = try snapshot.query(DockBadgeQuery.rooms, NoBindings()).map(\.room)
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
/// counts and whether the list holds it after a removal or a ban. It reads the room list's own rows, the rows the
/// window's badges come from. The list's invitations section also holds the user's own knocks (DC 10.5), which are no
/// invite: PN 1.11.2 counts pending invites only.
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
        SELECT e.section, m.own_membership, u.notify, u.highlight, h.kind
        FROM room_list_entry AS e
        JOIN room_meta AS m ON m.room_nid = e.room_nid
        LEFT JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
        LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
        """
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }
}

/// One room of `DockBadgeQuery`.
nonisolated struct DockBadgeRow: Sendable, SQLRowDecodable {
    /// The room as the badge counts it.
    let room: BadgeRoom

    /// Decodes one row: an invite counts (the list leaves out invites from ignored users), a knock and a held room
    /// never, and a joined room by its room-total counts once the counts projection wrote them.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let section = try row.code(ListSection.self, 0)
        let membership = try row.code(OwnMembership.self, 1)
        let notify = try row.optionalInt64(2)
        let highlight = try row.optionalInt64(3)
        let held = try row.optionalInt64(4) != nil
        switch (section, held, notify, highlight) {
        case (_, true, _, _): room = .other
        case (.invites, false, _, _): room = membership == .invited ? .invited(.notIgnored) : .other
        case (_, false, let notify?, let highlight?):
            room = .joined(notifications: .exact(Int(clamping: notify)), highlights: .exact(Int(clamping: highlight)))
        default: room = .other
        }
    }
}

/// The conversations whose summary says a message is blocked or failed (`send_queue` 3), newest failure first by the
/// commit that created the newest such message.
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
        JOIN outgoing AS o ON o.room_nid = s.room_nid AND o.phase IN (?1, ?2)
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
