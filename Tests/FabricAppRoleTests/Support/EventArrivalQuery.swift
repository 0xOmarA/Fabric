import FabricStore

/// The first arrival of a stored event.
enum EventArrivalQuery: StoreQuery, SyncStatement {
    /// By event ID.
    case ofEvent

    /// The event ID.
    typealias Bindings = String
    /// `event.first_arrival`.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT e.first_arrival FROM event AS e JOIN event_ref AS r ON r.event_nid = e.event_nid WHERE r.event_id = ?"
    }
}
