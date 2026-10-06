import FabricCore
import FabricStore
import FabricSync

/// Reads of relations, redactions and encryption the engine tests assert on.
extension EngineProbes {
    /// The reply count of the thread of `root`, when a summary exists.
    static func threadReplies(of root: EventId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int64? {
        try snapshot.query(ThreadSummaryProbe.replies, root.rawValue).first
    }

    /// The root of `event`'s thread assignment, when it is in a thread.
    static func threadRoot(of event: EventId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> String? {
        try snapshot.query(ThreadAssignmentProbe.root, event.rawValue).first
    }

    /// The events of the thread of `root` in thread order.
    static func threadOrder(of root: EventId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [String] {
        try snapshot.query(ThreadOrderProbe.events, root.rawValue)
    }

    /// Whether `event` is stored redacted.
    static func redacted(_ event: EventId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        try snapshot.query(RedactionProbe.state, event.rawValue).first == 2
    }

    /// The winning edit of `event`, when one is effective.
    static func effectiveEdit(of event: EventId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> String? {
        try snapshot.query(EffectiveEditProbe.edit, event.rawValue).first
    }

    /// The room's encryption state code (2 encrypted).
    static func encryptionState(of room: RoomId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int64? {
        try snapshot.query(EncryptionStateProbe.ofRoom, room.rawValue).first
    }
}

/// A thread's reply count.
private enum ThreadSummaryProbe: StoreQuery {
    /// By root event ID.
    case replies

    /// The root's event ID.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT t.reply_count FROM thread_summary AS t JOIN event_ref AS er ON er.event_nid = t.root_nid WHERE er.event_id = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// An event's thread root.
private enum ThreadAssignmentProbe: StoreQuery {
    /// By event ID.
    case root

    /// The event ID.
    typealias Bindings = String
    /// The root's event ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT root.event_id FROM event_thread AS t JOIN event_ref AS er ON er.event_nid = t.event_nid
        JOIN event_ref AS root ON root.event_nid = t.root_nid WHERE er.event_id = ?1 AND t.thread = 2
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A thread's events in order.
private enum ThreadOrderProbe: StoreQuery {
    /// By root event ID.
    case events

    /// The root's event ID.
    typealias Bindings = String
    /// An event ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT er.event_id FROM thread_item AS ti JOIN event_ref AS er ON er.event_nid = ti.event_nid
        JOIN event_ref AS root ON root.event_nid = ti.root_nid WHERE root.event_id = ?1 AND ti.kind = 1 ORDER BY ti.order_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// An event's redaction state.
private enum RedactionProbe: StoreQuery {
    /// By event ID.
    case state

    /// The event ID.
    typealias Bindings = String
    /// The code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT e.redaction FROM event AS e JOIN event_ref AS er ON er.event_nid = e.event_nid WHERE er.event_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// An event's effective edit.
private enum EffectiveEditProbe: StoreQuery {
    /// By event ID.
    case edit

    /// The event ID.
    typealias Bindings = String
    /// The edit's event ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT edit.event_id FROM event_effective AS ef JOIN event_ref AS er ON er.event_nid = ef.event_nid
        JOIN event_ref AS edit ON edit.event_nid = ef.edit_nid WHERE er.event_id = ?1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A room's encryption state.
private enum EncryptionStateProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT e.state FROM room_encryption AS e JOIN room_ref AS r ON r.room_nid = e.room_nid WHERE r.room_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
