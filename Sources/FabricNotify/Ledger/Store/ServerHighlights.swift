package import FabricCore
package import FabricStore

/// The mentions the server reports from before this device recorded any (`GET /notifications?only=highlight`, spec
/// `push.md` "Listing Notifications"): the Mentions list's older pages (DESIGN.md 3.5.6). The ledger records only what it
/// decided on this device (`HistoryStore`), so on a new sign-in the list starts short; the server's list fills it in as
/// the user scrolls to its end.
///
/// A reported event, once stored (fetched by ID, unplaced), gets a highlight record of `notify_history` like one the
/// ledger decided: the Mentions list and the Dock read one history, newest first. A record the ledger already has keeps
/// its own kind, since this device's decision wins over the server's. Only a room of the account's room list takes one:
/// a room the user left, or one the store does not hold, has no place to open the message in.
///
/// ```swift
/// for reported in page {
///     if case .recorded = try ServerHighlights.record(reported.event, room: reported.room, in: &txn) { added += 1 }
/// }
/// ```
package enum ServerHighlights {
    /// Records `event` of `room` as a highlight the server reported, in the thread of `threadRoot` when its cleartext
    /// `m.relates_to` names one, unless the history has it already.
    package static func record(_ event: EventId, room: RoomId, threadRoot: EventId?, in txn: inout WriteTransaction) throws(StoreFailure)
        -> ServerHighlightRecording
    {
        guard case .interned(let roomNid) = try txn.lookup(room), !(try txn.query(ListedRoomQuery.byRoom, roomNid.value)).isEmpty else {
            return .roomNotListed
        }
        guard case .interned(let reference) = try txn.lookup(event), reference.container == roomNid else {
            return .notStored
        }
        if let record = try txn.query(HistoryEventQuery.byEvent, event.rawValue).first {
            try ActivityHistoryImport.publish(after: record - 1, through: record, in: &txn)
            return .alreadyRecorded
        }
        try txn.execute(ServerHighlightWrite.insert, Parameters(roomNid, reference.nid, threadRoot?.rawValue), effect: CandidateStore.effect(room))
        if let record = try txn.query(HistoryEventQuery.byEvent, event.rawValue).first {
            try ActivityHistoryImport.publish(after: record - 1, through: record, in: &txn)
        }
        return .recorded
    }
}

/// What recording one reported highlight did.
package enum ServerHighlightRecording: Sendable, Equatable {
    /// A new record.
    case recorded
    /// The history had the event: the ledger decided it here, or an earlier page reported it.
    case alreadyRecorded
    /// The room is not in the account's room list.
    case roomNotListed
    /// The event is not stored in the room (the response named an event of another room, or a malformed one).
    case notStored
}

/// Reads whether a room is in the account's room list.
enum ListedRoomQuery: StoreQuery {
    /// By room.
    case byRoom

    /// The room's integer.
    typealias Bindings = Int64
    /// The room.
    typealias Row = Int64

    /// The SQL; `room_list_entry` by primary key.
    var sql: StaticString { "SELECT room_nid FROM room_list_entry WHERE room_nid = ?1" }
    /// `notify`, reading DC's `room_list_entry`.
    var module: SchemaModuleID { .notify }
}

/// Reads whether `notify_history` holds an event.
enum HistoryEventQuery: StoreQuery {
    /// By event ID.
    case byEvent

    /// The event ID.
    typealias Bindings = String
    /// The record.
    typealias Row = Int64

    /// The SQL; the unique index of `event_id`.
    var sql: StaticString { "SELECT record_id FROM notify_history WHERE event_id = ?1" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Writes a reported highlight to `notify_history`.
enum ServerHighlightWrite: StoreStatement {
    /// Inserts the record, leaving a record of the event alone.
    case insert

    /// Room, event, and the thread root's ID for a thread reply.
    typealias Bindings = Parameters<RoomNid, EventNid, String?>

    /// The SQL; the ID and time are the stored event's (`event` and `event_ref` by primary key), as the ledger's own records
    /// copy them. The thread root comes from the event's cleartext `m.relates_to`, read by the caller: the relations index
    /// runs at the end of the commit, after this insert, and a reply whose root the store lacks is still a thread reply.
    var sql: StaticString {
        """
        INSERT INTO notify_history (room_nid, event_id, thread_kind, thread_root_id, kind, origin_ts)
        SELECT ?1, r.event_id, CASE WHEN ?3 IS NULL THEN 1 ELSE 2 END, ?3, 1, e.origin_ts
        FROM event AS e JOIN event_ref AS r ON r.event_nid = e.event_nid
        WHERE e.event_nid = ?2
        ON CONFLICT (event_id) DO NOTHING
        """
    }
    /// `notify`, reading DC's `event` and `event_ref`.
    var module: SchemaModuleID { .notify }
}
