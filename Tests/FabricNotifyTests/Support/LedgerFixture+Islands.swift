import FabricCore
import FabricNotify
import FabricStore
import FabricSync

/// Islands (`/context` results) and events stored without placement (fetch by ID), written through DC's merge and
/// the event row DC's fetch stores.
extension LedgerFixture {
    /// Places `events` (oldest first) as a `/context` result around `focus`: a new island, or a fold into the
    /// sequences it overlaps.
    @discardableResult
    func island(_ room: RoomId, _ events: [TestEvent], focus: EventId) async throws -> MergeReport {
        try await write(.pagination(.random(), .focus)) { txn throws(StoreFailure) in
            let edges = ContextEdges(start: try! PaginationToken("cs_\(focus.rawValue)"), end: try! PaginationToken("ce_\(focus.rawValue)"))
            let batch = try! ServerOrderedBatch(room: room, events: events.map(\.batch), arrival: .context, edges: .context(edges))
            let outcome = try TimelineMerge.apply(batch, at: .island(focus: focus), evidence: .none, in: &txn)
            try ReceiptResolution.resolve(after: outcome, room: room, account: Self.me, in: &txn)
            switch outcome {
            case .applied(let report): return report
            case .siteGone(let gap): throw .constraint(ConstraintName(kind: .storeInvariant, detail: "site \(gap) gone"))
            }
        }
    }

    /// Stores `event` without placing it in any sequence (a reply target or relation target fetched by ID).
    func storeUnplaced(_ room: RoomId, _ event: TestEvent) async throws {
        try await write(.intent(.random(), .random())) { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            let reference = try txn.intern(event.id, receivedIn: roomNid)
            let sender = try txn.intern(event.sender)
            let raw = event.raw
            try txn.execute(
                TestEventInsert.unplaced, Parameters(reference.nid, roomNid, sender, event.type, raw, Int64(raw.count)),
                effect: .changes([.timeline: [.event(room, event.id)]]))
        }
    }

    /// The events of `room`'s main sequence, oldest first.
    func mainEvents(_ room: RoomId) async throws -> [EventNid] {
        try await read { snapshot throws(StoreFailure) in
            guard case .interned(let nid) = try snapshot.lookup(room) else {
                return []
            }
            return try snapshot.query(TestMainEventsQuery.ofRoom, nid).map { try! EventNid($0) }
        }
    }

    /// The items of `room`'s main sequence, oldest first: an event nid, or `nil` for a gap or boundary.
    func mainItems(_ room: RoomId) async throws -> [TestMainItem] {
        try await read { snapshot throws(StoreFailure) in
            guard case .interned(let nid) = try snapshot.lookup(room) else {
                return []
            }
            return try snapshot.query(TestMainItemsQuery.ofRoom, nid)
        }
    }
}

/// One item of a main sequence.
struct TestMainItem: Sendable, SQLRowDecodable {
    /// The event, for event items.
    let event: Int64?
    /// The gap, for gap items.
    let gap: Int64?

    /// Decodes `event_nid, gap_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        event = try row.optionalInt64(0)
        gap = try row.optionalInt64(1)
    }
}

/// Inserts an event row without an item.
enum TestEventInsert: StoreStatement {
    /// A message event fetched by ID.
    case unplaced

    /// Event, room, sender, type, raw, size.
    typealias Bindings = Parameters<EventNid, RoomNid, UserNid, String, [UInt8], Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT OR IGNORE INTO event (event_nid, room_nid, sender_nid, type, state_key, origin_ts, decode, redaction, redacted_by, raw, raw_size,
                                     first_arrival, first_commit, timeline_entry)
        VALUES (?1, ?2, ?3, ?4, NULL, 1700000000000, 1, 1, NULL, ?5, ?6, 6, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1), 1)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Reads a room's main events.
enum TestMainEventsQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The event nid.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT ti.event_nid FROM timeline_item AS ti JOIN timeline_sequence AS s ON s.sequence_id = ti.sequence_id
        WHERE s.room_nid = ?1 AND s.role = 1 AND ti.kind = 1 ORDER BY ti.order_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Reads a room's main items.
enum TestMainItemsQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The item.
    typealias Row = TestMainItem

    /// The SQL.
    var sql: StaticString {
        """
        SELECT ti.event_nid, ti.gap_id FROM timeline_item AS ti JOIN timeline_sequence AS s ON s.sequence_id = ti.sequence_id
        WHERE s.room_nid = ?1 AND s.role = 1 ORDER BY ti.order_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
