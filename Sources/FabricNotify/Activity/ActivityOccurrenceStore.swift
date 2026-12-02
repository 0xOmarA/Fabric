internal import FabricCore
internal import FabricStore
internal import FabricSync

/// The inbox stores identities and placement keys. Preview text remains in the original event store.
struct ActivityOccurrenceWrite: StoreStatement {
    typealias Bindings = Parameters<String, RoomNid, EventNid?, EventNid?, UserNid?, EventNid?, Int64, Int64, String, Int64, [UInt8]?, [UInt8]?, String?, Int>

    let module: SchemaModuleID = .notify
    let heat: StatementHeat = .hot
    var sql: StaticString {
            """
            INSERT INTO activity_occurrence
              (occurrence_id, room_nid, event_nid, target_nid, actor_nid, root_nid, reasons, origin_ts,
               group_key, membership_epoch, attention_key, receipt_key, reaction, initially_unread, first_seen_commit)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14,
                    (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
            ON CONFLICT(occurrence_id) DO UPDATE SET
              actor_nid = excluded.actor_nid, reasons = excluded.reasons, root_nid = excluded.root_nid,
              group_key = excluded.group_key, attention_key = excluded.attention_key,
              receipt_key = max(COALESCE(activity_occurrence.receipt_key, X''), COALESCE(excluded.receipt_key, X'')),
              reaction = excluded.reaction
            WHERE activity_occurrence.reasons <> excluded.reasons OR activity_occurrence.root_nid IS NOT excluded.root_nid
               OR activity_occurrence.attention_key IS NOT excluded.attention_key
               OR excluded.receipt_key > COALESCE(activity_occurrence.receipt_key, X'')
            """
    }
}

/// Keep source removal atomic with layout and badge invalidation. Private dispositions survive a replay.
enum ActivityWithdraw: StoreStatement {
    case event
    case room
    case ignored

    typealias Bindings = Int64
    var module: SchemaModuleID { .notify }
    var heat: StatementHeat { .ordinary }
    var sql: StaticString {
        switch self {
        case .event:
            "DELETE FROM activity_occurrence WHERE event_nid = ?1 OR target_nid = ?1 OR root_nid = ?1"
        case .room:
            "DELETE FROM activity_occurrence WHERE room_nid = ?1"
        case .ignored:
            "DELETE FROM activity_occurrence WHERE actor_nid = ?1"
        }
    }
}

/// Read only comparable own receipts. Main and thread receipts share a main-sequence placement key, and an
/// unthreaded receipt can cover either. The receipt index starts with the already resolved room and user.
struct ActivityReceiptRead: StoreQuery {
    typealias Bindings = Parameters<RoomNid, UserNid, Int64>
    typealias Row = [UInt8]

    let module: SchemaModuleID = .notify
    let heat: StatementHeat = .hot
    var sql: StaticString {
            """
            SELECT resolved_key FROM receipt
            WHERE room_nid = ?1 AND user_nid = ?2 AND receipt_type IN (1, 2)
              AND resolved_key IS NOT NULL
              AND (thread = 1 OR (thread = 2 AND ?3 = -1) OR (thread = 3 AND thread_root_nid = ?3))
            ORDER BY resolved_key DESC LIMIT 1
            """
    }
}

struct ActivityReceiptAdvance: StoreStatement {
    typealias Bindings = Parameters<RoomNid, UserNid>
    let module: SchemaModuleID = .notify
    let heat: StatementHeat = .ordinary
    var sql: StaticString {
            """
            UPDATE activity_occurrence AS occurrence SET receipt_key = (
              SELECT max(r.resolved_key) FROM receipt AS r
              WHERE r.room_nid = ?1 AND r.user_nid = ?2 AND r.receipt_type IN (1, 2)
                AND (r.thread = 1 OR (r.thread = 2 AND occurrence.root_nid IS NULL) OR r.thread_root_nid = occurrence.root_nid)
            )
            WHERE occurrence.room_nid = ?1 AND occurrence.attention_key IS NOT NULL
              AND EXISTS (
                SELECT 1 FROM receipt AS r
                WHERE r.room_nid = ?1 AND r.user_nid = ?2 AND r.receipt_type IN (1, 2)
                  AND (r.thread = 1 OR (r.thread = 2 AND occurrence.root_nid IS NULL) OR r.thread_root_nid = occurrence.root_nid)
                  AND r.resolved_key >= occurrence.attention_key AND r.resolved_key > COALESCE(occurrence.receipt_key, X'')
              )
            """
    }
}

/// The currently valid reaction additions, using the same resolved relation keys as the timeline.
struct ActivityReactionRead: StoreQuery {
    typealias Bindings = EventNid
    typealias Row = ActivityReaction

    let module: SchemaModuleID = .notify
    let heat: StatementHeat = .hot
    var sql: StaticString {
            """
            SELECT a.relating_nid, a.key FROM event_relation AS a
            JOIN event AS e ON e.event_nid = a.relating_nid AND e.redaction = 1
            WHERE a.target_nid = ?1 AND a.rel_type = 2 AND a.validity = 1
              AND EXISTS (SELECT 1 FROM timeline_item AS t WHERE t.event_nid = a.relating_nid)
              AND NOT EXISTS (
                SELECT 1 FROM event_relation AS other
                JOIN event AS source ON source.event_nid = other.relating_nid AND source.redaction = 1
                WHERE other.target_nid = a.target_nid AND other.rel_type = 2 AND other.validity = 1
                  AND other.sender_nid = a.sender_nid AND other.key_norm = a.key_norm
                  AND EXISTS (SELECT 1 FROM timeline_item AS t WHERE t.event_nid = other.relating_nid)
                  AND (other.order_ts, other.relating_nid) < (a.order_ts, a.relating_nid)
              )
            ORDER BY a.order_ts, a.relating_nid
            """
    }
}

struct ActivityReaction: Sendable, SQLRowDecodable {
    let event: EventNid
    let key: String

    init(row: borrowing RowCursor) throws(StoreFailure) {
        event = try row.eventNid(0)
        key = try row.text(1)
    }
}

/// The first qualifying participation in a root, so an older reply stays outside after a subsequent own reply.
struct ActivityParticipationWrite: StoreStatement {
    typealias Bindings = Parameters<RoomNid, EventNid, [UInt8]>
    let module: SchemaModuleID = .notify
    let heat: StatementHeat = .hot
    var sql: StaticString {
            """
            INSERT INTO activity_thread_participation (room_nid, root_nid, order_key) VALUES (?1, ?2, ?3)
            ON CONFLICT(room_nid, root_nid) DO UPDATE SET order_key = excluded.order_key
            WHERE excluded.order_key < activity_thread_participation.order_key
            """
    }
}

struct ActivityThreadRead: StoreQuery {
    typealias Bindings = Parameters<RoomNid, EventNid>
    typealias Row = ActivityThreadState
    let module: SchemaModuleID = .notify
    let heat: StatementHeat = .hot
    var sql: StaticString {
            """
            SELECT f.setting, p.order_key FROM (SELECT ?1 AS room_nid, ?2 AS root_nid) AS requested
            LEFT JOIN activity_thread_follow AS f USING (room_nid, root_nid)
            LEFT JOIN activity_thread_participation AS p USING (room_nid, root_nid)
            """
    }
}

struct ActivityThreadState: Sendable, SQLRowDecodable {
    let follow: ActivityPost.ThreadFollow
    let participation: [UInt8]?

    init(row: borrowing RowCursor) throws(StoreFailure) {
        switch try row.optionalInt64(0) {
        case 0: follow = .off
        case 1: follow = .followed
        default: follow = .inherit
        }
        participation = try row.optionalBlob(1)
    }
}

struct ActivityRoomInterestRead: StoreQuery {
    typealias Bindings = RoomNid
    typealias Row = ActivityRoomInterest
    let module: SchemaModuleID = .notify
    let heat: StatementHeat = .hot
    var sql: StaticString { "SELECT all_posts, every_thread FROM activity_room_interest WHERE room_nid = ?1" }
}

struct ActivityRoomInterest: Sendable, SQLRowDecodable {
    let allPosts: Bool?
    let everyThread: Bool

    init(row: borrowing RowCursor) throws(StoreFailure) {
        allPosts = try row.optionalInt64(0).map { $0 != 0 }
        everyThread = try row.optionalInt64(1) == 1
    }
}
