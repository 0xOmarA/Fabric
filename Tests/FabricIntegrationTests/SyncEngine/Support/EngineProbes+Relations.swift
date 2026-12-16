import FabricCore
import FabricStore
import FabricSync

/// Reads of relations, redactions and encryption the engine tests assert on.
extension EngineProbes {
    /// The reply count of the thread of `root`, when a summary exists.
    static func threadReplies(of root: EventId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int64? {
        try snapshot.query(threadSummaryProbe, root.rawValue).first
    }

    /// The root of `event`'s thread assignment, when it is in a thread.
    static func threadRoot(of event: EventId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> String? {
        try snapshot.query(threadAssignmentProbe, event.rawValue).first
    }

    /// The events of the thread of `root` in thread order.
    static func threadOrder(of root: EventId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [String] {
        try snapshot.query(threadOrderProbe, root.rawValue)
    }

    /// Whether `event` is stored redacted.
    static func redacted(_ event: EventId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        try snapshot.query(redactionProbe, event.rawValue).first == 2
    }

    /// The winning edit of `event`, when one is effective.
    static func effectiveEdit(of event: EventId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> String? {
        try snapshot.query(effectiveEditProbe, event.rawValue).first
    }

    /// The room's encryption state code (2 encrypted).
    static func encryptionState(of room: RoomId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int64? {
        try snapshot.query(encryptionStateProbe, room.rawValue).first
    }
}

/// A thread's reply count.
/// Binds the root's event ID.
private let threadSummaryProbe: some StoreQuery<String, Int64> = SyncModule.query(
    "SELECT t.reply_count FROM thread_summary AS t JOIN event_ref AS er ON er.event_nid = t.root_nid WHERE er.event_id = ?1"
)

/// An event's thread root.
/// Binds the event ID.
private let threadAssignmentProbe: some StoreQuery<String, String> = SyncModule.query(
    """
    SELECT root.event_id FROM event_thread AS t JOIN event_ref AS er ON er.event_nid = t.event_nid
    JOIN event_ref AS root ON root.event_nid = t.root_nid WHERE er.event_id = ?1 AND t.thread = 2
    """
)

/// A thread's events in order.
/// Binds the root's event ID.
private let threadOrderProbe: some StoreQuery<String, String> = SyncModule.query(
    """
    SELECT er.event_id FROM thread_item AS ti JOIN event_ref AS er ON er.event_nid = ti.event_nid
    JOIN event_ref AS root ON root.event_nid = ti.root_nid WHERE root.event_id = ?1 AND ti.kind = 1 ORDER BY ti.order_key
    """
)

/// An event's redaction state.
/// Binds the event ID.
private let redactionProbe: some StoreQuery<String, Int64> = SyncModule.query(
    "SELECT e.redaction FROM event AS e JOIN event_ref AS er ON er.event_nid = e.event_nid WHERE er.event_id = ?1"
)

/// An event's effective edit.
/// Binds the event ID.
private let effectiveEditProbe: some StoreQuery<String, String> = SyncModule.query(
    """
    SELECT edit.event_id FROM event_effective AS ef JOIN event_ref AS er ON er.event_nid = ef.event_nid
    JOIN event_ref AS edit ON edit.event_nid = ef.edit_nid WHERE er.event_id = ?1
    """
)

/// A room's encryption state.
/// Binds the room ID.
private let encryptionStateProbe: some StoreQuery<String, Int64> = SyncModule.query(
    "SELECT e.state FROM room_encryption AS e JOIN room_ref AS r ON r.room_nid = e.room_nid WHERE r.room_id = ?1"
)
