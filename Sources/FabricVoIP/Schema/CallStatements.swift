internal import FabricCore
internal import FabricStore

// Statements of module `voip` and the reads of DC's `sync` tables the call projection makes (DC 22: ES reads
// DC's timeline rows and declares DC's input kinds). One enum per binding shape.

/// `call_event` by event.
/// Runs per dirty event.
enum CallEventByEvent: StoreQuery, VoIPStatement, HotStatement {
    /// The query.
    case row
    /// The event.
    typealias Bindings = EventNid
    /// A call event row.
    typealias Row = CallEventRow
    /// The SQL.
    var sql: StaticString {
        """
        SELECT event_nid, room_nid, call_id, kind, sender_nid, party, origin_ts, detail
        FROM call_event WHERE event_nid = ?1
        """
    }
}

/// The `call_event` rows of one call in reduction order.
/// Runs per recomputed call.
enum CallEventsOfCall: StoreQuery, VoIPStatement, HotStatement {
    /// The query.
    case rows
    /// Room and call ID.
    typealias Bindings = Parameters<RoomNid, String>
    /// A call event row.
    typealias Row = CallEventRow
    /// The SQL.
    var sql: StaticString {
        """
        SELECT event_nid, room_nid, call_id, kind, sender_nid, party, origin_ts, detail
        FROM call_event WHERE room_nid = ?1 AND call_id = ?2 ORDER BY origin_ts, event_nid
        """
    }
}

/// The `call_event` rows of one room, for the audit.
enum CallEventsOfRoom: StoreQuery, VoIPStatement {
    /// The query.
    case rows
    /// The room.
    typealias Bindings = RoomNid
    /// A call event row.
    typealias Row = CallEventRow
    /// The SQL.
    var sql: StaticString {
        """
        SELECT event_nid, room_nid, call_id, kind, sender_nid, party, origin_ts, detail
        FROM call_event WHERE room_nid = ?1 ORDER BY event_nid
        """
    }
}

/// Writes one `call_event` row.
/// Runs per stored call event.
enum CallEventUpsert: VoIPStatement, HotStatement {
    /// Insert or replace by event.
    case row
    /// The row.
    typealias Bindings = CallEventRow
    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO call_event (event_nid, room_nid, call_id, kind, sender_nid, party, origin_ts, detail)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
        ON CONFLICT (event_nid) DO UPDATE SET room_nid = ?2, call_id = ?3, kind = ?4, sender_nid = ?5, party = ?6,
          origin_ts = ?7, detail = ?8
        """
    }
}

/// Removes the `call_event` row of an event that no longer settles a call (redacted, re-decrypted).
/// Runs per dirty event.
enum CallEventDelete: VoIPStatement, HotStatement {
    /// By event.
    case row
    /// The event.
    typealias Bindings = EventNid
    /// The SQL.
    var sql: StaticString { "DELETE FROM call_event WHERE event_nid = ?1" }
}

/// Removes every row of one room, before a rebuild.
enum CallRoomDelete: VoIPStatement {
    /// The room's call events.
    case events
    /// The room's calls.
    case calls
    /// The room.
    typealias Bindings = RoomNid
    /// The SQL.
    var sql: StaticString {
        switch self {
        case .events: "DELETE FROM call_event WHERE room_nid = ?1"
        case .calls: "DELETE FROM call WHERE room_nid = ?1"
        }
    }
}

/// One `call` row by room and call ID.
/// Runs per recomputed call and per reader lookup.
enum CallByKey: StoreQuery, VoIPStatement, HotStatement {
    /// The query.
    case row
    /// Room and call ID.
    typealias Bindings = Parameters<RoomNid, String>
    /// A call row.
    typealias Row = CallRow
    /// The SQL.
    var sql: StaticString {
        """
        SELECT room_nid, call_id, direction, caller_nid, caller_party, invite_event_nid, invitee, media, lifetime_ms,
               origin_ts, age_ms, level, phase, hangup_reason, answer_origin, answer_party
        FROM call WHERE room_nid = ?1 AND call_id = ?2
        """
    }
}

/// One `call` row by its invite event.
/// Runs per changed record PN reads.
enum CallByInvite: StoreQuery, VoIPStatement, HotStatement {
    /// The query.
    case row
    /// The invite event.
    typealias Bindings = EventNid
    /// A call row.
    typealias Row = CallRow
    /// The SQL.
    var sql: StaticString {
        """
        SELECT room_nid, call_id, direction, caller_nid, caller_party, invite_event_nid, invitee, media, lifetime_ms,
               origin_ts, age_ms, level, phase, hangup_reason, answer_origin, answer_party
        FROM call WHERE invite_event_nid = ?1
        """
    }
}

/// The open (invited or answered) calls of one room, which a membership change can settle.
/// Runs per membership change.
enum CallsOpenInRoom: StoreQuery, VoIPStatement, HotStatement {
    /// The query.
    case rows
    /// The room.
    typealias Bindings = RoomNid
    /// A call row.
    typealias Row = CallRow
    /// The SQL.
    var sql: StaticString {
        """
        SELECT room_nid, call_id, direction, caller_nid, caller_party, invite_event_nid, invitee, media, lifetime_ms,
               origin_ts, age_ms, level, phase, hangup_reason, answer_origin, answer_party
        FROM call WHERE room_nid = ?1 AND phase IN (1, 2)
        """
    }
}

/// Every `call` row of one room, for rebuilds and the audit.
enum CallsOfRoom: StoreQuery, VoIPStatement {
    /// The query.
    case rows
    /// The room.
    typealias Bindings = RoomNid
    /// A call row.
    typealias Row = CallRow
    /// The SQL.
    var sql: StaticString {
        """
        SELECT room_nid, call_id, direction, caller_nid, caller_party, invite_event_nid, invitee, media, lifetime_ms,
               origin_ts, age_ms, level, phase, hangup_reason, answer_origin, answer_party
        FROM call WHERE room_nid = ?1 ORDER BY call_id
        """
    }
}

/// Answered calls whose invite is at least as new as a bound, newest first (`ActiveCallState`).
/// Runs per ring decision.
enum CallsAnsweredSince: StoreQuery, VoIPStatement, HotStatement {
    /// The query.
    case rows
    /// The oldest `origin_ts` considered.
    typealias Bindings = Int64
    /// A call row.
    typealias Row = CallRow
    /// The SQL.
    var sql: StaticString {
        """
        SELECT room_nid, call_id, direction, caller_nid, caller_party, invite_event_nid, invitee, media, lifetime_ms,
               origin_ts, age_ms, level, phase, hangup_reason, answer_origin, answer_party
        FROM call WHERE phase = 2 AND origin_ts >= ?1 ORDER BY origin_ts DESC, invite_event_nid DESC
        """
    }
}

/// Writes one `call` row.
/// Runs per changed call.
enum CallUpsert: VoIPStatement, HotStatement {
    /// Insert or replace by key.
    case row
    /// The row.
    typealias Bindings = CallRow
    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO call (room_nid, call_id, direction, caller_nid, caller_party, invite_event_nid, invitee, media,
                          lifetime_ms, origin_ts, age_ms, level, phase, hangup_reason, answer_origin, answer_party)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16)
        ON CONFLICT (room_nid, call_id) DO UPDATE SET direction = ?3, caller_nid = ?4, caller_party = ?5,
          invite_event_nid = ?6, invitee = ?7, media = ?8, lifetime_ms = ?9, origin_ts = ?10, age_ms = ?11,
          level = ?12, phase = ?13, hangup_reason = ?14, answer_origin = ?15, answer_party = ?16
        """
    }
}

/// Removes one `call` row whose invite is gone.
/// Runs per removed call.
enum CallDelete: VoIPStatement, HotStatement {
    /// By key.
    case row
    /// Room and call ID.
    typealias Bindings = Parameters<RoomNid, String>
    /// The SQL.
    var sql: StaticString { "DELETE FROM call WHERE room_nid = ?1 AND call_id = ?2" }
}

/// One stored event, as the projection decodes it.
/// Runs per dirty event.
enum StoredEventQuery: StoreQuery, SyncStatement, HotStatement {
    /// By event.
    case row
    /// The event.
    typealias Bindings = EventNid
    /// The stored event.
    typealias Row = StoredEventRow
    /// The SQL.
    var sql: StaticString { "SELECT room_nid, sender_nid, type, origin_ts, raw FROM event WHERE event_nid = ?1" }
}

/// The events of one room that can be call events: `m.call.*` and every encrypted event (rebuild and audit).
enum RoomCallEventScan: StoreQuery, SyncStatement {
    /// The query.
    case candidates
    /// The room.
    typealias Bindings = RoomNid
    /// The event integer.
    typealias Row = EventNid
    /// The SQL; the range on `type` uses `event_room_type`.
    var sql: StaticString {
        """
        SELECT event_nid FROM event
        WHERE room_nid = ?1 AND ((type >= 'm.call.' AND type < 'm.call/') OR type = 'm.room.encrypted')
        ORDER BY event_nid
        """
    }
}

/// One member's membership in one room.
/// Runs per recomputed call.
enum MemberMembershipQuery: StoreQuery, SyncStatement, HotStatement {
    /// By room and user.
    case row
    /// Room and user.
    typealias Bindings = Parameters<RoomNid, UserNid>
    /// The membership.
    typealias Row = MembershipRow
    /// The SQL.
    var sql: StaticString { "SELECT membership FROM room_member WHERE room_nid = ?1 AND user_nid = ?2" }
}

/// A membership read from `room_member`.
struct MembershipRow: Sendable, SQLRowDecodable {
    /// The membership.
    let membership: Membership

    /// Decodes `membership`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        membership = try row.code(Membership.self, 0)
    }
}

extension CallEventRow: SQLBindable {
    /// Binds the columns of `CallEventUpsert` in order.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try Parameters(event, room, call.rawValue, fact.kind, sender, party?.rawValue, originTimestamp, fact.detail)
            .bind(to: &cursor)
    }
}

extension CallRow: SQLBindable {
    /// Binds the columns of `CallUpsert` in order.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try Parameters(
            slot.room, slot.call.rawValue, direction, caller, callerParty?.rawValue, invite, invitee, media,
            lifetimeMilliseconds, originTimestamp, ageMilliseconds, levelCode, phase.code, phase.hangupReason,
            answerOrigin, answerParty
        ).bind(to: &cursor)
    }
}
