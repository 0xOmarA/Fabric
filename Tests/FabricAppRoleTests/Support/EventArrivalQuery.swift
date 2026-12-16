import FabricStore

/// The first arrival of a stored event.
/// Binds the event ID.
/// `event.first_arrival`.
let eventArrivalQuery: some StoreQuery<String, Int64> = SyncModule.query(
    "SELECT e.first_arrival FROM event AS e JOIN event_ref AS r ON r.event_nid = e.event_nid WHERE r.event_id = ?"
)

/// The main timeline's gaps in order, by room ID.
let mainTimelineGaps: some StoreQuery<String, Int64> = SyncModule.query(
    """
    SELECT i.gap_id FROM timeline_item AS i
    JOIN timeline_sequence AS s ON s.sequence_id = i.sequence_id
    JOIN room_ref AS r ON r.room_nid = s.room_nid
    WHERE r.room_id = ?1 AND s.role = 1 AND i.gap_id IS NOT NULL ORDER BY i.order_key
    """
)
