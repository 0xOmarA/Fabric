internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import FabricSync

/// The member list's page and coverage reads (DC 9.3: "one query over `room_member` joined with `member_display`").
///
/// DC names `MemberRepository.page(room:filter:range:)` as that one query; presentation runs the same shape inside
/// its own snapshot so the page, the coverage label and the count describe one store version (PERF-07). The page
/// seeks `room_member_by_membership` (joined members first, then invited, each by user ID), so it never walks the
/// room (lint L11).
nonisolated enum MemberPageQuery: StoreQuery {
    /// Joined and invited members, in membership then user order.
    case present
    /// Members whose membership is `knock` (requests to join), in user order.
    case knocking

    /// The room integer and the probe limit.
    typealias Bindings = Parameters<Int64, Int64>
    /// One member.
    typealias Row = MemberPageRow

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .present:
            """
            SELECT m.user_id, m.membership, d.name, m.avatar_mxc, NULL, NULL
            FROM room_member AS m
            LEFT JOIN member_display AS d ON d.room_nid = m.room_nid AND d.user_nid = m.user_nid
            WHERE m.room_nid = ?1 AND m.membership IN (1, 2)
            ORDER BY m.membership, m.user_id
            LIMIT ?2
            """
        case .knocking:
            """
            SELECT m.user_id, m.membership, d.name, m.avatar_mxc, e.origin_ts, e.raw
            FROM room_member AS m
            LEFT JOIN member_display AS d ON d.room_nid = m.room_nid AND d.user_nid = m.user_nid
            LEFT JOIN room_state AS s ON s.room_nid = m.room_nid AND s.type = 'm.room.member' AND s.state_key = m.user_id AND s.validity = 1
            LEFT JOIN event AS e ON e.event_nid = s.event_nid AND e.redaction = 1
            WHERE m.room_nid = ?1 AND m.membership = 3
            ORDER BY m.user_id
            LIMIT ?2
            """
        }
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs at every member-list update.
    var heat: StatementHeat { .hot }
}

/// One joined member's row, for the members the list leads with whatever page holds them (the room's creators, admins
/// and moderators). Seeks `room_member_by_membership` on the room, `join` and the user.
nonisolated enum MemberLeadQuery: StoreQuery {
    /// The member, while joined.
    case joined

    /// The room integer and the user ID.
    typealias Bindings = Parameters<Int64, String>
    /// The member.
    typealias Row = MemberPageRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT m.user_id, m.membership, d.name, m.avatar_mxc, NULL, NULL
        FROM room_member AS m
        LEFT JOIN member_display AS d ON d.room_nid = m.room_nid AND d.user_nid = m.user_nid
        WHERE m.room_nid = ?1 AND m.membership = 1 AND m.user_id = ?2
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs at every member-list update, once per member led with.
    var heat: StatementHeat { .hot }
}

/// How many of a room's members hold one membership: the invited and the knocking, which the Members tab counts in full
/// while it pages through the joined. Seeks `room_member_by_membership`, so it reads only that membership's entries.
nonisolated enum MemberShareQuery: StoreQuery {
    /// One room's members of one membership.
    case ofMembership

    /// The room integer and the membership code.
    typealias Bindings = Parameters<Int64, Int64>
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT COUNT(*) FROM room_member WHERE room_nid = ?1 AND membership = ?2"
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs at every member-list update.
    var heat: StatementHeat { .hot }
}

/// A room's member coverage and count.
nonisolated enum MemberCoverageQuery: StoreQuery {
    /// One room.
    case ofRoom

    /// The room integer.
    typealias Bindings = Int64
    /// The coverage columns.
    typealias Row = MemberCoverageRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT m.member_coverage, m.member_coverage_commit, m.member_partial_reason, c.present
        FROM room_meta AS m LEFT JOIN room_member_count AS c ON c.room_nid = m.room_nid
        WHERE m.room_nid = ?1
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs at every member-list update.
    var heat: StatementHeat { .hot }
}

/// One member of a page.
nonisolated struct MemberPageRow: SQLRowDecodable, Sendable {
    /// The member.
    let user: UserId
    /// Joined or invited.
    let membership: Membership
    /// The disambiguated name, when the summary projection wrote one.
    let name: String?
    /// The avatar, when the member event names a valid one.
    let avatar: MxcUri?

    /// A request's original event time, when the current member state holds it.
    let requestedAt: ServerInstant?
    /// The person's submitted request note, when a readable event holds it.
    let requestReason: UserText?

    /// Decodes the member and optional request fields; text that is no longer a user ID or an mxc URI is
    /// `corruptRow(.outOfRange)`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let text = try row.text(0)
        guard let user = try? UserId(text) else {
            throw row.failure(0, .outOfRange)
        }
        self.user = user
        membership = try row.code(Membership.self, 1)
        name = try row.optionalText(2)
        let avatarText = try row.optionalText(3)
        switch avatarText.map({ try? MxcUri($0) }) {
        case .none: avatar = nil
        case .some(.some(let uri)): avatar = uri
        case .some(.none): throw row.failure(3, .outOfRange)
        }
        requestedAt = try row.optionalInt64(4).map(ServerInstant.init(milliseconds:))
        if let bytes = try row.optionalBlob(5) {
            let root: JSONView
            do {
                root = try RawJSON(bytes: bytes).document().root
            } catch {
                throw row.failure(5, .undecodableJSON)
            }
            let reason = root["content"].flatMap { try? MemberContent(json: $0) }?.reason
            requestReason = reason.flatMap { $0.isEmpty ? nil : UserText($0) }
        } else {
            requestReason = nil
        }
    }
}

/// A room's member coverage, as DC's room meta stores it (DC 9.3, backbone 5.5).
nonisolated struct MemberCoverageRow: SQLRowDecodable, Sendable {
    /// Whether the list is complete, and why not.
    let completeness: Completeness
    /// Joined and invited members, the user's own row included, when the count row exists.
    let present: Int64?

    /// Decodes the coverage columns; a reason present exactly when partial, with DC's reason codes (DC 3.2:
    /// `member_partial_reason` holds an `UnknownReason` code, 1 to 4); anything else is `corruptRow`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let coverage = try row.code(MemberCoverage.self, 0)
        let commit = try row.int64(1)
        switch (coverage, try row.optionalInt64(2)) {
        case (.complete, .none):
            guard let established = try? CommitSeq(commit) else {
                throw row.failure(1, .outOfRange)
            }
            completeness = .complete(asOf: established)
        case (.partial, .some(let code)):
            guard let reason = Self.reason(of: code) else {
                throw row.failure(2, .unknownCode(code))
            }
            completeness = .partial(reason)
        case (.complete, .some), (.partial, .none):
            throw row.failure(2, .outOfRange)
        }
        present = try row.optionalInt64(3)
    }

    /// The reason a stored code names (DC's `UnknownReasonCode`).
    private static func reason(of code: Int64) -> UnknownReason? {
        switch code {
        case 1: .notYetLoaded
        case 2: .partialData
        case 3: .notReportedByServer
        case 4: .staleAfterContinuityLoss
        default: nil
        }
    }
}
