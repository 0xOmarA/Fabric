internal import FabricStore

// The timeline reads of the latest-event pointer (DC 10.3): an event's slot through the unique index
// `timeline_item_event`, and items before a key through the primary key, newest first and bounded.

/// Where an event is placed, with the commit that placed it (hot).
enum EventSlotQuery: StoreQuery {
    /// By event.
    case ofEvent

    /// The event.
    typealias Bindings = EventNid
    /// The slot.
    typealias Row = EventSlot

    /// The SQL.
    var sql: StaticString {
        "SELECT sequence_id, order_key, inserted_commit FROM timeline_item WHERE event_nid = ?"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per changed event.
    var heat: StatementHeat { .hot }
}

/// The items of a sequence before a key, newest first, at most a bound (hot: the pointer's bounded scan).
enum ItemsBelowQuery: StoreQuery {
    /// Items before the key.
    case newestFirst

    /// The sequence, the key and the bound.
    typealias Bindings = Parameters<SequenceID, OrderKey, Int64>
    /// One item.
    typealias Row = ScannedItem

    /// The SQL.
    var sql: StaticString {
        """
        SELECT order_key, event_nid FROM timeline_item WHERE sequence_id = ?1 AND order_key < ?2
        ORDER BY order_key DESC LIMIT ?3
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Bounded by the scan limit.
    var heat: StatementHeat { .hot }
}

/// The newest items of a sequence, at most a bound (hot: the start of a scan without a pointer).
enum NewestItemsQuery: StoreQuery {
    /// The newest items.
    case newestFirst

    /// The sequence and the bound.
    typealias Bindings = Parameters<SequenceID, Int64>
    /// One item.
    typealias Row = ScannedItem

    /// The SQL.
    var sql: StaticString {
        "SELECT order_key, event_nid FROM timeline_item WHERE sequence_id = ?1 ORDER BY order_key DESC LIMIT ?2"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Bounded by the scan limit.
    var heat: StatementHeat { .hot }
}

/// An event's slot.
struct EventSlot: Sendable, SQLRowDecodable {
    /// The sequence holding it.
    let sequence: SequenceID
    /// Its key.
    let order: OrderKey
    /// The commit that placed it there.
    let insertedCommit: Int64

    /// Decodes `sequence_id, order_key, inserted_commit`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        sequence = try row.sequenceID(0)
        order = try row.orderKey(1)
        insertedCommit = try row.int64(2)
    }
}

/// One item a scan reads: its key and the event it holds, if any (gaps and boundaries hold none).
struct ScannedItem: Sendable, SQLRowDecodable {
    /// The item's key.
    let order: OrderKey
    /// The event, for event items.
    let event: EventNid?

    /// Decodes `order_key, event_nid`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        order = try row.orderKey(0)
        event = try RelationColumns.optionalEvent(row, 1)
    }
}
