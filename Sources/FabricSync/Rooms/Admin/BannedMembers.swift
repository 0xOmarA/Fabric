package import FabricCore
internal import FabricJSON
package import FabricStore

/// Room Settings › Moderation's Banned People (DESIGN 3.18.8, R054): the members whose current `m.room.member` is `ban`,
/// newest ban first, each with the name it had before the ban when the store knows it, the ban's reason, who banned
/// them and when.
///
/// A page seeks `room_member_by_membership` to the room's bans and joins each one's member event, so its cost follows
/// the room's bans, never its members (lint L11), and thousands of bans page in steps of `BannedPageSize`. A ban whose
/// person was unbanned since is gone from the list, because their member event is `leave` now. The page says whether
/// the room's member list is complete: a lazily loaded room may hold bans the store has not seen.
///
/// ```swift
/// let page = try RoomFacts(account: me).bannedMembers(of: room, from: .first, size: .standard, in: snapshot)
/// if case .more(let cursor) = page.continuation { next = try facts.bannedMembers(of: room, from: .after(cursor), ...) }
/// ```
extension RoomFacts {
    /// One page of `room`'s banned members from `position`, at most `size` of them.
    package func bannedMembers<T: RoomStateQuerying & ~Copyable>(
        of room: RoomId, from position: BannedPagePosition, size: BannedPageSize, in txn: borrowing T
    ) throws(StoreFailure) -> BannedMembersPage {
        guard case .interned(let nid) = try txn.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: txn) else {
            return BannedMembersPage(members: [], continuation: .end, completeness: .partial(.notYetLoaded))
        }
        let probe = size.count + 1
        let rows: [BannedMemberRow] =
            switch position {
            case .first: try txn.query(FirstBannedPageQuery.newestFirst, Parameters(nid, probe))
            case .after(let cursor): try txn.query(NextBannedPageQuery.newestFirst, Parameters(nid, cursor.bannedAt, cursor.user, probe))
            }
        let shown = rows.prefix(Int(clamping: size.count))
        let continuation: BannedPageContinuation =
            if rows.count > shown.count, let last = shown.last {
                .more(BannedCursor(bannedAt: last.bannedAt, user: last.member.user.rawValue))
            } else {
                .end
            }
        return BannedMembersPage(members: shown.map(\.member), continuation: continuation, completeness: meta.memberCoverage)
    }
}

/// One page of a room's banned members.
package struct BannedMembersPage: Sendable, Equatable {
    /// The banned members, newest ban first (ties by user ID).
    package let members: [BannedMember]
    /// Whether more bans follow.
    package let continuation: BannedPageContinuation
    /// Whether the room's member list, and so its bans, is complete.
    package let completeness: Completeness
}

/// One banned member.
package struct BannedMember: Sendable, Equatable {
    /// The person banned.
    package let user: UserId
    /// Their name from before the ban, when the store knows it.
    package let name: BannedMemberName
    /// The ban's reason.
    package let reason: StatedReason
    /// Who banned them.
    package let bannedBy: UserId
    /// When, by the ban event's server timestamp.
    package let bannedAt: ServerInstant
}

/// The name a banned member had.
package enum BannedMemberName: Sendable, Equatable {
    /// The display name the ban event or the member event it replaced states.
    case known(UserText)
    /// Neither states one: the list shows the user ID.
    case notStated
}

/// Where a page of banned members starts.
package enum BannedPagePosition: Sendable, Equatable {
    /// The newest ban.
    case first
    /// After the last member of an earlier page.
    case after(BannedCursor)
}

/// Whether bans follow a page.
package enum BannedPageContinuation: Sendable, Equatable {
    /// More bans follow from this cursor.
    case more(BannedCursor)
    /// The page holds the oldest ban.
    case end
}

/// The position after one banned member: the ban's server timestamp and the member's user ID, the page order's key.
package struct BannedCursor: Sendable, Hashable {
    /// The ban's server timestamp in milliseconds.
    let bannedAt: Int64
    /// The member's user ID.
    let user: String
}

/// How many banned members one page holds, from 1 to 500.
package struct BannedPageSize: Sendable, Equatable {
    /// The count.
    package let count: Int64

    /// The size of a Banned People page.
    package static let standard = BannedPageSize(clamping: 100)

    /// `count` members, held between 1 and 500.
    package init(clamping count: Int) {
        self.count = Int64(min(max(count, 1), 500))
    }
}

/// The first page of a room's bans.
enum FirstBannedPageQuery: StoreQuery {
    /// Newest ban first, then by user ID.
    case newestFirst

    /// The room and the probe limit.
    typealias Bindings = Parameters<RoomNid, Int64>
    /// One ban.
    typealias Row = BannedMemberRow

    /// The SQL: a seek of `room_member_by_membership` to the room's bans, each joined to its member event and sender.
    var sql: StaticString {
        """
        SELECT m.user_id, e.origin_ts, u.user_id, e.raw
        FROM room_member AS m
        JOIN room_state AS s ON s.room_nid = m.room_nid AND s.type = 'm.room.member' AND s.state_key = m.user_id
        JOIN event AS e ON e.event_nid = s.event_nid
        JOIN user_ref AS u ON u.user_nid = e.sender_nid
        WHERE m.room_nid = ?1 AND m.membership = 5
        ORDER BY e.origin_ts DESC, m.user_id
        LIMIT ?2
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A later page of a room's bans.
enum NextBannedPageQuery: StoreQuery {
    /// Newest ban first, then by user ID, after a cursor.
    case newestFirst

    /// The room, the cursor's timestamp and user ID, and the probe limit.
    typealias Bindings = Parameters<RoomNid, Int64, String, Int64>
    /// One ban.
    typealias Row = BannedMemberRow

    /// The SQL: `FirstBannedPageQuery`'s, after the cursor.
    var sql: StaticString {
        """
        SELECT m.user_id, e.origin_ts, u.user_id, e.raw
        FROM room_member AS m
        JOIN room_state AS s ON s.room_nid = m.room_nid AND s.type = 'm.room.member' AND s.state_key = m.user_id
        JOIN event AS e ON e.event_nid = s.event_nid
        JOIN user_ref AS u ON u.user_nid = e.sender_nid
        WHERE m.room_nid = ?1 AND m.membership = 5 AND (e.origin_ts < ?2 OR (e.origin_ts = ?2 AND m.user_id > ?3))
        ORDER BY e.origin_ts DESC, m.user_id
        LIMIT ?4
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One ban as the page queries read it.
struct BannedMemberRow: Sendable, SQLRowDecodable {
    /// The member as the page shows it.
    let member: BannedMember
    /// The ban's server timestamp, the page order's first key.
    let bannedAt: Int64

    /// Decodes `user_id, origin_ts, sender user_id, raw`; text that is no longer a user ID and stored bytes that no
    /// longer parse are store damage.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let user: UserId
        let sender: UserId
        do {
            user = try UserId(try row.text(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
        bannedAt = try row.int64(1)
        do {
            sender = try UserId(try row.text(2))
        } catch {
            throw row.failure(2, .outOfRange)
        }
        let root: JSONView
        do {
            root = try RawJSON(bytes: try row.blob(3)).document().root
        } catch {
            throw .corruptRow(RowLocation(module: .sync, column: "event.raw", defect: .undecodableJSON))
        }
        member = BannedMember(
            user: user, name: Self.name(in: root), reason: Self.reason(in: root), bannedBy: sender, bannedAt: ServerInstant(milliseconds: bannedAt))
    }

    /// The ban's `reason`, when it states a string.
    private static func reason(in root: JSONView) -> StatedReason {
        guard let reason = try? root["content"]?["reason"]?.string() else {
            return .none
        }
        return .stated(reason)
    }

    /// The name from before the ban: the ban content's `displayname`, else the replaced member event's
    /// (`unsigned.prev_content`), when either states a string.
    private static func name(in root: JSONView) -> BannedMemberName {
        let stated = (try? root["content"]?["displayname"]?.string()) ?? (try? root["unsigned"]?["prev_content"]?["displayname"]?.string())
        guard let stated else {
            return .notStated
        }
        return .known(UserText(stated))
    }
}
