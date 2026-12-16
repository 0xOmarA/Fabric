internal import FabricCore
internal import FabricStore

// Statements of module `voip` and the reads of DC's `sync` tables the call projection makes (DC 22: ES reads
// DC's timeline rows and declares DC's input kinds). One enum per binding shape.

/// `call_event` by event.
/// Runs per dirty event.
enum CallEventByEvent {
    /// Binds the event.
    static let row: some HotQuery<EventNid, CallEventRow> = VoIPModule.hotQuery(
        """
        SELECT event_nid, room_nid, call_id, kind, sender_nid, party, origin_ts, detail
        FROM call_event WHERE event_nid = ?1
        """
    )
}

/// The `call_event` rows of one call in reduction order.
/// Runs per recomputed call.
enum CallEventsOfCall {
    /// Room and call ID.
    static let rows: some HotQuery<Parameters<RoomNid, String>, CallEventRow> = VoIPModule.hotQuery(
        """
        SELECT event_nid, room_nid, call_id, kind, sender_nid, party, origin_ts, detail
        FROM call_event WHERE room_nid = ?1 AND call_id = ?2 ORDER BY origin_ts, event_nid
        """
    )
}

/// The `call_event` rows of one room, for the audit.
enum CallEventsOfRoom {
    /// Binds the room.
    static let rows: some StoreQuery<RoomNid, CallEventRow> = VoIPModule.query(
        """
        SELECT event_nid, room_nid, call_id, kind, sender_nid, party, origin_ts, detail
        FROM call_event WHERE room_nid = ?1 ORDER BY event_nid
        """
    )
}

/// Writes one `call_event` row.
/// Runs per stored call event.
enum CallEventUpsert {
    /// Insert or replace by event.
    static let row: some HotStatement<CallEventRow> = VoIPModule.hotStatement(
        """
        INSERT INTO call_event (event_nid, room_nid, call_id, kind, sender_nid, party, origin_ts, detail)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
        ON CONFLICT (event_nid) DO UPDATE SET room_nid = ?2, call_id = ?3, kind = ?4, sender_nid = ?5, party = ?6,
          origin_ts = ?7, detail = ?8
        """
    )
}

/// Removes the `call_event` row of an event that no longer settles a call (redacted, re-decrypted).
/// Runs per dirty event.
enum CallEventDelete {
    /// Binds the event.
    static let row: some HotStatement<EventNid> = VoIPModule.hotStatement("DELETE FROM call_event WHERE event_nid = ?1")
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
enum CallByKey {
    /// Room and call ID.
    static let row: some HotQuery<Parameters<RoomNid, String>, CallRow> = VoIPModule.hotQuery(
        """
        SELECT room_nid, call_id, direction, caller_nid, caller_party, invite_event_nid, invitee, media, lifetime_ms,
               origin_ts, age_ms, level, phase, hangup_reason, answer_origin, answer_party
        FROM call WHERE room_nid = ?1 AND call_id = ?2
        """
    )
}

/// One `call` row by its invite event.
/// Runs per changed record PN reads.
enum CallByInvite {
    /// Binds the invite event.
    static let row: some HotQuery<EventNid, CallRow> = VoIPModule.hotQuery(
        """
        SELECT room_nid, call_id, direction, caller_nid, caller_party, invite_event_nid, invitee, media, lifetime_ms,
               origin_ts, age_ms, level, phase, hangup_reason, answer_origin, answer_party
        FROM call WHERE invite_event_nid = ?1
        """
    )
}

/// The open (invited or answered) calls of one room, which a membership change can settle.
/// Runs per membership change.
enum CallsOpenInRoom {
    /// Binds the room.
    static let rows: some HotQuery<RoomNid, CallRow> = VoIPModule.hotQuery(
        """
        SELECT room_nid, call_id, direction, caller_nid, caller_party, invite_event_nid, invitee, media, lifetime_ms,
               origin_ts, age_ms, level, phase, hangup_reason, answer_origin, answer_party
        FROM call WHERE room_nid = ?1 AND phase IN (1, 2)
        """
    )
}

/// Every `call` row of one room, for rebuilds and the audit.
enum CallsOfRoom {
    /// Binds the room.
    static let rows: some StoreQuery<RoomNid, CallRow> = VoIPModule.query(
        """
        SELECT room_nid, call_id, direction, caller_nid, caller_party, invite_event_nid, invitee, media, lifetime_ms,
               origin_ts, age_ms, level, phase, hangup_reason, answer_origin, answer_party
        FROM call WHERE room_nid = ?1 ORDER BY call_id
        """
    )
}

/// Answered calls whose invite is at least as new as a bound, newest first (`ActiveCallState`).
/// Runs per ring decision.
enum CallsAnsweredSince {
    /// Binds the oldest `origin_ts` considered.
    static let rows: some HotQuery<Int64, CallRow> = VoIPModule.hotQuery(
        """
        SELECT room_nid, call_id, direction, caller_nid, caller_party, invite_event_nid, invitee, media, lifetime_ms,
               origin_ts, age_ms, level, phase, hangup_reason, answer_origin, answer_party
        FROM call WHERE phase = 2 AND origin_ts >= ?1 ORDER BY origin_ts DESC, invite_event_nid DESC
        """
    )
}

/// Writes one `call` row.
/// Runs per changed call.
enum CallUpsert {
    /// Insert or replace by key.
    static let row: some HotStatement<CallRow> = VoIPModule.hotStatement(
        """
        INSERT INTO call (room_nid, call_id, direction, caller_nid, caller_party, invite_event_nid, invitee, media,
                          lifetime_ms, origin_ts, age_ms, level, phase, hangup_reason, answer_origin, answer_party)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16)
        ON CONFLICT (room_nid, call_id) DO UPDATE SET direction = ?3, caller_nid = ?4, caller_party = ?5,
          invite_event_nid = ?6, invitee = ?7, media = ?8, lifetime_ms = ?9, origin_ts = ?10, age_ms = ?11,
          level = ?12, phase = ?13, hangup_reason = ?14, answer_origin = ?15, answer_party = ?16
        """
    )
}

/// Removes one `call` row whose invite is gone.
/// Runs per removed call.
enum CallDelete {
    /// Room and call ID.
    static let row: some HotStatement<Parameters<RoomNid, String>> = VoIPModule.hotStatement(
        "DELETE FROM call WHERE room_nid = ?1 AND call_id = ?2"
    )
}

/// One stored event, as the projection decodes it.
/// Runs per dirty event.
enum StoredEventQuery {
    /// Binds the event.
    static let row: some HotQuery<EventNid, StoredEventRow> = SyncModule.hotQuery(
        "SELECT room_nid, sender_nid, type, origin_ts, raw FROM event WHERE event_nid = ?1"
    )
}

/// The events of one room that can be call events: `m.call.*` and every encrypted event (rebuild and audit).
enum RoomCallEventScan {
    /// Binds the room.
    /// The range on `type` uses `event_room_type`.
    static let candidates: some StoreQuery<RoomNid, EventNid> = SyncModule.query(
        """
        SELECT event_nid FROM event
        WHERE room_nid = ?1 AND ((type >= 'm.call.' AND type < 'm.call/') OR type = 'm.room.encrypted')
        ORDER BY event_nid
        """
    )
}

/// One member's membership in one room.
/// Runs per recomputed call.
enum MemberMembershipQuery {
    /// Room and user.
    static let row: some HotQuery<Parameters<RoomNid, UserNid>, MembershipRow> = SyncModule.hotQuery(
        "SELECT membership FROM room_member WHERE room_nid = ?1 AND user_nid = ?2"
    )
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
