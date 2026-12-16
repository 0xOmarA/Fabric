import FabricAccount
import FabricE2EE
import FabricStore

/// The stored identity binding, if one exists.
let bindingProbe: some StoreQuery<NoBindings, Int64> = AccountModule.query("SELECT id FROM identity_binding")

/// The retired guest stores recorded by `sync.carryHeld` (DC 9.10).
let carriedFromKeys: some StoreQuery<NoBindings, String> = SyncModule.query("SELECT account_key FROM carried_from ORDER BY account_key")

/// Marks a room's current outbound session as retiring.
let retireRoomOutbound: some StoreStatement<RoomNid> = E2EEModule.statement("UPDATE outbound_megolm SET retirement = 2 WHERE room_nid = ?")

/// A room opening recorded for this room ID.
let roomOpenedProbe: some StoreQuery<String, Int64> = SyncModule.query(
    "SELECT o.room_nid FROM room_opened AS o JOIN room_ref AS r ON r.room_nid = o.room_nid WHERE r.room_id = ?1"
)

/// Counts all inbound sessions.
let inboundSessionCount: some StoreQuery<NoBindings, Int64> = E2EEModule.query("SELECT count(*) FROM inbound_megolm")

/// Counts the timeline items placing an event, by event ID.
let timelineItemCountByEventID: some StoreQuery<String, Int64> = SyncModule.query(
    "SELECT count(*) FROM timeline_item AS t JOIN event_ref AS e ON e.event_nid = t.event_nid WHERE e.event_id = ?1 AND t.kind = 1"
)

/// The gaps in a thread, by root event ID.
let threadGapsProbe: some StoreQuery<String, Int64> = SyncModule.query(
    "SELECT g.gap_id FROM thread_gap AS g JOIN event_ref AS er ON er.event_nid = g.root_nid WHERE er.event_id = ?1 ORDER BY g.gap_id"
)

/// The account's own membership code, by room ID.
let ownMembershipProbe: some StoreQuery<String, Int64> = SyncModule.query(
    "SELECT m.own_membership FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1"
)
