internal import FabricCore
internal import FabricStore
internal import FabricSync

/// Visible reasons, requested reasons, disposition, unread, rooms, signed sender mask, and optional VIP actor IDs.
typealias ActivityFilterBindings = Parameters<Int64, Int64, Int, Int, String?, Int64, String?>

enum ActivityGroupQuery: StoreQuery {
    case page

    typealias Bindings = Parameters<ActivityFilterBindings, Int, Int64?, String?, String?, Int>
    typealias Row = ActivityGroupKey

    var module: SchemaModuleID { .notify }
    var sql: StaticString {
        """
        WITH matched AS (
          SELECT group_key, origin_ts, occurrence_id,
            row_number() OVER (PARTITION BY group_key ORDER BY origin_ts DESC, occurrence_id DESC) AS newest
          FROM activity_visible
          WHERE (reasons & ?1) <> 0 AND (?2 = 0 OR (reasons & ?1 & ?2) <> 0)
            AND cleared = ?3 AND (?4 = 0 OR unread = 1)
            AND (?5 IS NULL OR room_nid IN (SELECT value FROM json_each(?5)))
            AND (?6 = 0 OR (?6 > 0 AND (reasons & ?6) <> 0) OR (?6 < 0 AND (reasons & -?6) = 0))
            AND (?7 IS NULL OR actor_nid IN (SELECT value FROM json_each(?7)))
        ), latest AS (
          SELECT group_key, origin_ts, occurrence_id, count(*) OVER () AS total FROM matched WHERE newest = 1
        )
        SELECT group_key, origin_ts, occurrence_id, total FROM latest
          WHERE (?9 IS NULL OR (?8 = 0 AND (origin_ts, occurrence_id, group_key) < (?9, ?10, ?11))
                          OR (?8 = 1 AND (origin_ts, occurrence_id, group_key) > (?9, ?10, ?11)))
        ORDER BY
          CASE WHEN ?8 = 0 THEN origin_ts END DESC, CASE WHEN ?8 = 0 THEN occurrence_id END DESC,
          CASE WHEN ?8 = 0 THEN group_key END DESC,
          CASE WHEN ?8 = 1 THEN origin_ts END, CASE WHEN ?8 = 1 THEN occurrence_id END,
          CASE WHEN ?8 = 1 THEN group_key END
        LIMIT ?12
        """
    }
}

struct ActivityGroupKey: Sendable, SQLRowDecodable {
    let group: String
    let cursor: ActivityCursor
    /// Counted over all matching groups before the cursor and limit are applied.
    let matchingGroups: Int64

    init(row: borrowing RowCursor) throws(StoreFailure) {
        group = try row.text(0)
        cursor = ActivityCursor(time: try row.int64(1), occurrence: try row.text(2), group: group)
        matchingGroups = try row.int64(3)
    }
}

enum ActivityMembersQuery: StoreQuery {
    case group

    typealias Bindings = Parameters<ActivityFilterBindings, String>
    typealias Row = ActivityMember

    var module: SchemaModuleID { .notify }
    var sql: StaticString {
        """
        SELECT occurrence_id, room_nid, target_nid, actor_nid, root_nid, reasons & ?1, origin_ts, unread, reaction, invitation_outcome
        FROM activity_visible
        WHERE group_key = ?8 AND (reasons & ?1) <> 0 AND (?2 = 0 OR (reasons & ?1 & ?2) <> 0)
          AND cleared = ?3 AND (?4 = 0 OR unread = 1)
          AND (?5 IS NULL OR room_nid IN (SELECT value FROM json_each(?5)))
          AND (?6 = 0 OR (?6 > 0 AND (reasons & ?6) <> 0) OR (?6 < 0 AND (reasons & -?6) = 0))
          AND (?7 IS NULL OR actor_nid IN (SELECT value FROM json_each(?7)))
        ORDER BY origin_ts DESC, occurrence_id DESC
        """
    }
}

/// Reads candidate membership in newest-first order, before the search predicate groups any row.
enum ActivitySearchCandidates: StoreQuery {
    /// One batch of visible occurrences in descending cursor order.
    case page
    /// The Activity filter, optional publication boundary and exclusive position.
    typealias Bindings = Parameters<ActivityFilterBindings, Int64?, Int64, String?, Int>
    /// A member and the group it would join if its rendered content matches.
    typealias Row = ActivitySearchCandidate
    /// The Activity schema owner.
    var module: SchemaModuleID { .notify }
    /// Small plain message envelopes travel with their metadata. Larger messages and encrypted
    /// events still resolve individually. On the first page a blob sorts beyond every text ID,
    /// including when an occurrence has the maximum representable timestamp.
    var sql: StaticString {
        """
        SELECT occurrence_id, room_nid, target_nid, actor_nid, root_nid, reasons & ?1, origin_ts, unread, reaction, invitation_outcome, group_key,
               (SELECT event_id FROM event_ref WHERE event_nid = visible.target_nid),
               (SELECT edit_nid FROM event_effective WHERE event_nid = visible.target_nid),
               (SELECT raw FROM event WHERE event_nid = visible.target_nid AND type = 'm.room.message'
                  AND redaction = 1 AND length(raw) <= 4096)
        FROM activity_visible AS visible
        WHERE (reasons & ?1) <> 0 AND (?2 = 0 OR (reasons & ?1 & ?2) <> 0)
          AND cleared = ?3 AND (?4 = 0 OR unread = 1)
          AND (?5 IS NULL OR room_nid IN (SELECT value FROM json_each(?5)))
          AND (?6 = 0 OR (?6 > 0 AND (reasons & ?6) <> 0) OR (?6 < 0 AND (reasons & -?6) = 0))
          AND (?7 IS NULL OR actor_nid IN (SELECT value FROM json_each(?7)))
          AND (?8 IS NULL OR (SELECT first_seen_commit FROM activity_occurrence WHERE occurrence_id = visible.occurrence_id) <= ?8)
          AND (origin_ts, occurrence_id) < (?9, coalesce(?10, X''))
        ORDER BY origin_ts DESC, occurrence_id DESC
        LIMIT ?11
        """
    }
}

/// One occurrence eligible for local text matching.
struct ActivitySearchCandidate: Sendable, SQLRowDecodable {
    /// The canonical notification whose data can be searched.
    let member: ActivityMember
    /// The stable group ID.
    let group: String

    /// Scoped to the batch, never held in a matched group. Ignore an edited message's
    /// original text so only the current, authorized version can match.
    let plainMessage: [UInt8]?

    init(row: borrowing RowCursor) throws(StoreFailure) {
        let source: ActivitySearchSource?
        if let text = try row.optionalText(11) {
            guard let event = try? EventId(text) else { throw row.failure(11, .outOfRange) }
            source = ActivitySearchSource(event: event, edit: try row.optionalEventNid(12))
        } else {
            source = nil
        }
        plainMessage = if let source, source.edit == nil { try row.optionalBlob(13) } else { nil }
        member = try ActivityMember(row: row, source: source)
        group = try row.text(10)
    }
}

/// The event and its effective edit as of this read. A nil edit means the original is current.
struct ActivitySearchSource: Sendable {
    let event: EventId
    let edit: EventNid?
}

struct ActivityMember: Sendable, SQLRowDecodable {
    let id: String
    let room: RoomNid
    let target: EventNid?
    let actor: UserNid?
    let root: EventNid?
    let reasons: ActivityReasons
    let time: Int64
    let unread: Bool
    let reaction: String?
    /// The currently actionable invitation or its retained neutral result, if this is an invite.
    let invitation: ActivityInvitationOutcome
    let source: ActivitySearchSource?

    init(row: borrowing RowCursor) throws(StoreFailure) {
        try self.init(row: row, source: nil)
    }

    init(row: borrowing RowCursor, source: ActivitySearchSource?) throws(StoreFailure) {
        self.source = source
        id = try row.text(0)
        room = try row.roomNid(1)
        target = try row.optionalEventNid(2)
        actor = try row.optionalInt64(3).map { value throws(StoreFailure) in
            do {
                return try UserNid(value)
            } catch {
                throw row.failure(3, .outOfRange)
            }
        }
        root = try row.optionalEventNid(4)
        reasons = ActivityReasons(rawValue: try row.int64(5))
        time = try row.int64(6)
        unread = try row.int64(7) != 0
        reaction = try row.optionalText(8)
        invitation = try row.code(ActivityInvitationOutcome.self, 9)
    }
}

enum ActivityGroupCount: StoreQuery {
    case all

    typealias Bindings = ActivityFilterBindings
    typealias Row = Int64
    var module: SchemaModuleID { .notify }
    var sql: StaticString {
        """
        SELECT count(DISTINCT group_key) FROM activity_visible
        WHERE (reasons & ?1) <> 0 AND (?2 = 0 OR (reasons & ?1 & ?2) <> 0)
          AND cleared = ?3 AND (?4 = 0 OR unread = 1)
          AND (?5 IS NULL OR room_nid IN (SELECT value FROM json_each(?5)))
          AND (?6 = 0 OR (?6 > 0 AND (reasons & ?6) <> 0) OR (?6 < 0 AND (reasons & -?6) = 0))
          AND (?7 IS NULL OR actor_nid IN (SELECT value FROM json_each(?7)))
        """
    }
}

enum ActivityMatchingQuery: StoreQuery {
    case all

    typealias Bindings = Parameters<ActivityFilterBindings, Int64?>
    typealias Row = ActivitySelectionMember
    var module: SchemaModuleID { .notify }
    var sql: StaticString {
        """
        SELECT occurrence_id, group_key, unread FROM activity_visible AS visible
        WHERE (reasons & ?1) <> 0 AND (?2 = 0 OR (reasons & ?1 & ?2) <> 0)
          AND cleared = ?3 AND (?4 = 0 OR unread = 1)
          AND (?5 IS NULL OR room_nid IN (SELECT value FROM json_each(?5)))
          AND (?6 = 0 OR (?6 > 0 AND (reasons & ?6) <> 0) OR (?6 < 0 AND (reasons & -?6) = 0))
          AND (?7 IS NULL OR actor_nid IN (SELECT value FROM json_each(?7)))
          AND (?8 IS NULL OR (SELECT first_seen_commit FROM activity_occurrence WHERE occurrence_id = visible.occurrence_id) <= ?8)
        """
    }
}

/// An eligible notification and its group for a bulk operation.
struct ActivitySelectionMember: Sendable, SQLRowDecodable {
    /// The exact occurrence the operation may affect.
    let id: String
    /// The group the occurrence matched under.
    let group: String

    let unread: Bool

    /// Decodes the identities and disposition from the same store snapshot.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        id = try row.text(0)
        group = try row.text(1)
        unread = try row.int64(2) != 0
    }
}

enum ActivityBadgeQuery: StoreQuery {
    case all

    typealias Bindings = Parameters<Int64, Int64, Int64, Int64, Int64>
    typealias Row = ActivityBadgeRow
    var module: SchemaModuleID { .notify }
    var sql: StaticString {
        """
        SELECT count(*) FILTER (WHERE (reasons & ?1 & ?2) <> 0),
               count(*) FILTER (WHERE (reasons & ?1 & ?3) <> 0 AND (reasons & ?1 & ?2) <> 0),
               count(*) FILTER (WHERE (reasons & ?1 & ?4) <> 0 AND (reasons & ?1 & ?2) <> 0),
               count(*) FILTER (WHERE (reasons & ?1 & ?5) <> 0 AND (reasons & ?1 & ?2) <> 0),
               count(*) FILTER (WHERE (reasons & ?1 & ?5) <> 0 AND (reasons & ?1 & ?2) = 0)
        FROM activity_visible WHERE unread = 1 AND cleared = 0
        """
    }
}

struct ActivityBadgeRow: Sendable, SQLRowDecodable {
    let badge: ActivityBadge
    let directs: ActivityBadge
    let mentions: ActivityBadge
    let threads: ActivityBadge

    init(row: borrowing RowCursor) throws(StoreFailure) {
        let threadOnly = try row.int64(4) > 0
        badge = Self.badge(try row.int64(0), dot: threadOnly)
        directs = Self.badge(try row.int64(1))
        mentions = Self.badge(try row.int64(2))
        threads = Self.badge(try row.int64(3), dot: threadOnly)
    }

    private static func badge(_ count: Int64, dot: Bool = false) -> ActivityBadge {
        if count > 0 { return .count(Int(clamping: count)) }
        return dot ? .dot : .none
    }
}

/// Counts distinct matching occurrences for one saved baseline, without constructing groups or previews.
enum ActivitySavedBadgeQuery: StoreQuery {
    /// The requested definition and account's source settings.
    case one
    /// The normal member filter, followed by the enabled numbered and thread reason masks.
    typealias Bindings = Parameters<ActivityFilterBindings, Int64, Int64>
    /// The two count classes resolve to a number, a dot or no mark.
    typealias Row = ActivitySavedBadgeRow
    /// The owner of the unread projection.
    var module: SchemaModuleID { .notify }
    /// Reads the saved definition's unread subset before grouping.
    var sql: StaticString {
        """
        SELECT count(*) FILTER (WHERE (reasons & ?1 & ?8) <> 0),
               count(*) FILTER (WHERE (reasons & ?1 & ?9) <> 0 AND (reasons & ?1 & ?8) = 0)
        FROM activity_visible
        WHERE (reasons & ?1) <> 0 AND (?2 = 0 OR (reasons & ?1 & ?2) <> 0)
          AND cleared = ?3 AND (?4 = 0 OR unread = 1)
          AND (?5 IS NULL OR room_nid IN (SELECT value FROM json_each(?5)))
          AND (?6 = 0 OR (?6 > 0 AND (reasons & ?6) <> 0) OR (?6 < 0 AND (reasons & -?6) = 0))
          AND (?7 IS NULL OR actor_nid IN (SELECT value FROM json_each(?7)))
        """
    }
}

/// The account's existing badge rules applied to one saved view.
struct ActivitySavedBadgeRow: Sendable, SQLRowDecodable {
    /// The exact mark for the tab.
    let badge: ActivityBadge
    /// A positive numbered count takes precedence over an unnumbered thread dot.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let count = try row.int64(0)
        if count > 0 { badge = .count(Int(clamping: count)) }
        else { badge = try row.int64(1) > 0 ? .dot : .none }
    }
}

enum ActivitySourcesRead: StoreQuery {
    case all

    typealias Bindings = NoBindings
    typealias Row = ActivitySourcesRow
    var module: SchemaModuleID { .notify }
    var sql: StaticString { "SELECT direct, room_posts, reminders, suggestions, count_thread FROM activity_sources WHERE id = 1" }
}

struct ActivitySourcesRow: Sendable, SQLRowDecodable {
    let value: ActivitySources

    init(row: borrowing RowCursor) throws(StoreFailure) {
        var settings = ActivitySources()
        settings.directMessages = try row.int64(0) != 0
        settings.roomPosts = try row.int64(1) != 0
        settings.reminders = try row.int64(2) != 0
        settings.suggestions = try row.int64(3) != 0
        settings.countThreadReplies = try row.int64(4) != 0
        value = settings
    }
}

/// The people the account has put in Favourites through their direct conversations.
enum ActivityVIPs: StoreQuery {
    /// Returns people currently represented by a favourite direct conversation.
    case people
    /// The persisted favourites section code.
    typealias Bindings = Int64
    /// The account-local numeric user identity.
    typealias Row = Int64
    /// Uses the notification reader’s account snapshot.
    var module: SchemaModuleID { .notify }
    /// Resolves validated direct-room mappings against the current room list.
    var sql: StaticString {
        """
        SELECT DISTINCT u.user_nid FROM room_list_entry AS l
        JOIN room_ref AS r USING (room_nid)
        JOIN direct_entry AS d ON d.room_key = r.room_id AND d.validity = 1
        JOIN user_ref AS u ON u.user_id = d.user_key
        WHERE l.section = ?1
        """
    }
}
