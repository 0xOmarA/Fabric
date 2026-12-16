import FabricStore

/// The first arrival of a stored event.
enum EventArrivalQuery {
    /// Binds the event ID.
    /// `event.first_arrival`.
    static let ofEvent: some StoreQuery<String, Int64> = SyncModule.query(
        "SELECT e.first_arrival FROM event AS e JOIN event_ref AS r ON r.event_nid = e.event_nid WHERE r.event_id = ?"
    )
}
