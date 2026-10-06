import FabricCore
import FabricNotify
import FabricStore
import FabricSync
import FabricWork

/// Gap rows written the way DC's merge writes them, for the coalescing DC performs when two existing gaps meet (DC
/// 7.3: the older gap survives under its own ID, the newer one is deleted).
extension LedgerFixture {
    /// Inserts a gap directly after `after`'s item in the room's main sequence; `marked` decides whether the
    /// transaction marks the room's timeline (and so runs the ledger, which gives a gap placed after the horizon its
    /// work), or is bookkeeping only.
    @discardableResult
    func insertGap(_ room: RoomId, after: GapID, marked: GapMarking) async throws -> GapID {
        try await write(.commandImport(.random())) { txn throws(StoreFailure) in
            guard let anchor = try txn.query(TestGapItemQuery.ofGap, after.value).first else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "anchor gap missing"))
            }
            let effect: StatementEffect =
                switch marked {
                case .timeline: .changes([.timeline: [.room(room)]])
                case .bookkeeping: .bookkeeping
                }
            try txn.execute(TestGapWrite.row, anchor.sequence, effect: effect)
            let gap = try txn.query(TestLastRowQuery.id, NoBindings()).first ?? 0
            try txn.execute(TestGapItemWrite.item, Parameters(anchor.sequence, anchor.key + [1], gap), effect: effect)
            return try! GapID(gap)
        }
    }

    /// DC's coalescing of `deleted` into the older adjacent `survivor`: the deleted gap's item and row go, the survivor
    /// keeps its ID.
    func coalesce(_ room: RoomId, survivor: GapID, deleted: GapID) async throws {
        try await write(.syncBatch(.random(), .incremental(.continuous(span: .seconds(5))), .final(index: 0), position: LedgerOrigins.digest("coalesce"))) { txn throws(StoreFailure) in
            try txn.execute(TestGapRemove.item, deleted.value, effect: .changes([.timeline: [.room(room)]]))
            try txn.execute(TestGapRemove.row, deleted.value, effect: .changes([.timeline: [.room(room)]]))
        }
    }

    /// Drains `NotifyWorkJob`: creates the intents the ledger marked.
    func runWorkJob() async throws {
        let job = NotifyWorkJob(kinds: kinds)
        while true {
            let planning = try await read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
            guard case .chunk(let plan) = planning else {
                return
            }
            let output = try await job.compute(plan)
            try await write(.job(NotifyWorkJob.name, .random())) { txn throws(StoreFailure) in
                _ = try job.commit(output, in: &txn)
            }
        }
    }

    /// Whether a live intent with this ID exists.
    func intentExists(_ intent: IntentID) async throws -> Bool {
        try await read { snapshot throws(StoreFailure) in try !snapshot.query(TestIntentQuery.byId, intent.bytes).isEmpty }
    }

    /// The gap-fill assignment of `intent`.
    func assignment(_ intent: IntentID) async throws -> GapFillAssignment {
        try await read { snapshot throws(StoreFailure) in try LedgerGapFillWorkSource().assignment(for: intent, in: snapshot) }
    }
}

/// Whether a test write runs the ledger.
enum GapMarking {
    /// It marks the room's timeline.
    case timeline
    /// It marks nothing.
    case bookkeeping
}

/// A gap item's sequence and key.
struct TestGapItem: Sendable, SQLRowDecodable {
    /// The sequence.
    let sequence: Int64
    /// The key.
    let key: [UInt8]

    /// Decodes `sequence_id, order_key`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        sequence = try row.int64(0)
        key = try row.blob(1)
    }
}

/// Reads a gap's item.
enum TestGapItemQuery: StoreQuery {
    /// By gap.
    case ofGap

    /// The gap ID.
    typealias Bindings = Int64
    /// The item.
    typealias Row = TestGapItem

    /// The SQL.
    var sql: StaticString { "SELECT sequence_id, order_key FROM timeline_item WHERE gap_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Inserts a gap row.
enum TestGapWrite: StoreStatement {
    /// A fillable gap with a backward token.
    case row

    /// The sequence.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO timeline_gap (sequence_id, backward_token, forward_token, cause, fill, attempts, last_failure, created_commit)
        VALUES (?1, 'b_inserted', NULL, 1, 1, 0, NULL, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Inserts a gap's item.
enum TestGapItemWrite: StoreStatement {
    /// The item.
    case item

    /// Sequence, key, gap.
    typealias Bindings = Parameters<Int64, [UInt8], Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO timeline_item (sequence_id, order_key, kind, event_nid, gap_id, boundary, inserted_commit)
        VALUES (?1, ?2, 2, NULL, ?3, NULL, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Removes a coalesced gap.
enum TestGapRemove: StoreStatement {
    /// Its item.
    case item
    /// Its row.
    case row

    /// The gap ID.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .item: "DELETE FROM timeline_item WHERE gap_id = ?1"
        case .row: "DELETE FROM timeline_gap WHERE gap_id = ?1"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Reads the last inserted rowid.
enum TestLastRowQuery: StoreQuery {
    /// The rowid.
    case id

    /// No parameters.
    typealias Bindings = NoBindings
    /// The rowid.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT last_insert_rowid()" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Reads an intent by ID.
enum TestIntentQuery: StoreQuery {
    /// By ID.
    case byId

    /// The ID bytes.
    typealias Bindings = [UInt8]
    /// The kind.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT kind FROM intent WHERE intent_id = ?1" }
    /// `work`.
    var module: SchemaModuleID { SchemaModuleID("work") }
}
