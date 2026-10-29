internal import FabricCore
internal import FabricStore

/// The page boundaries eviction needs (DC 16, `timeline_page_boundary(sequence_id, order_key, token)`): for every
/// back-pagination page, its `end` token on the page's oldest item, so the stretch older than that item can always be
/// paginated again after it was evicted.
///
/// A sync timeline's `prev_batch` is the same kind of token for the batch's oldest event (spec: the token to pass as
/// `from` to `/messages` for the events before the batch), and most history arrives by sync, so a live batch records
/// one too, at most once every `PageBoundarySpacing.items` items of the main sequence (100 in production): a busy
/// room's one-event batches would otherwise store one token per event, and eviction removes whole pages anyway. Boundaries are recorded only in the
/// main sequence; an island's boundaries are dropped when the island folds, because folding re-keys its items.
///
/// ```swift
/// try PageBoundaries.recordPage(batch, end: end, room: slots, in: &txn)
/// ```
enum PageBoundaries {
    /// Records a back-pagination page's `end` on the batch's oldest event, when it sits in the main sequence.
    static func recordPage(_ batch: ServerOrderedBatch, end: PaginationToken, slots: TimelineSlots, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        guard let position = try oldestMainPosition(of: batch, slots: slots, in: txn) else {
            return
        }
        try txn.execute(PageBoundaryWrite.upsert, Parameters(position.sequence, position.order, end.rawValue), effect: .bookkeeping)
    }

    /// Records a sync timeline's `prev_batch` on the batch's oldest event, unless the newest boundary before it is fewer
    /// than `spacing.items` main items away (counting the boundary's own item).
    static func recordSyncBatch(
        _ batch: ServerOrderedBatch, prevBatch: PaginationToken, slots: TimelineSlots, spacing: PageBoundarySpacing,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        guard let position = try oldestMainPosition(of: batch, slots: slots, in: txn) else {
            return
        }
        if let newest = try txn.query(PageBoundaryNewestQuery.below, Parameters(position.sequence, position.order)).first {
            let between =
                try txn.query(PageBoundarySpanQuery.between, Parameters(position.sequence, newest, position.order, spacing.items)).first ?? 0
            guard between >= spacing.items else {
                return
            }
        }
        try txn.execute(PageBoundaryWrite.upsert, Parameters(position.sequence, position.order, prevBatch.rawValue), effect: .bookkeeping)
    }

    /// Drops the boundaries of an island that folded into another sequence.
    static func dropSequence(_ sequence: SequenceID, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(PageBoundaryDropSequence.all, sequence, effect: .bookkeeping)
    }

    /// Where the batch's oldest event of this room sits, when that is the main sequence.
    private static func oldestMainPosition(of batch: ServerOrderedBatch, slots: TimelineSlots, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> SlotPosition?
    {
        guard let oldest = batch.events.first, case .interned(let reference) = try txn.lookup(oldest.id), reference.container == slots.roomNid,
            let position = try slots.position(ofEvent: reference.nid, txn), case .main = position.role
        else {
            return nil
        }
        return position
    }
}

/// How far apart the page boundaries recorded from sync timelines are, at least, in main items (DC 16, CR-W13-37).
///
/// Production uses `standard`, 100 items. A test lowers it so that a few dozen events make several pages, rather than
/// putting hundreds of events through every projection to see two; the initialiser refuses a spacing below one item.
///
/// ```swift
/// _ = try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, spacing: try PageBoundarySpacing(items: 10), in: &txn)
/// ```
package struct PageBoundarySpacing: Sendable, Hashable {
    /// The main items between two boundaries recorded from sync timelines, at least.
    package let items: Int64

    /// DC 16's 100 items.
    package static let standard = PageBoundarySpacing(validated: 100)

    /// A spacing of `items` main items, which must be positive.
    package init(items: Int64) throws(PageBoundarySpacingError) {
        guard items > 0 else {
            throw .notPositive
        }
        self.init(validated: items)
    }

    /// A spacing known to be positive.
    private init(validated items: Int64) {
        self.items = items
    }
}

/// Why a page boundary spacing was refused.
package enum PageBoundarySpacingError: Error, Sendable, Equatable {
    /// The spacing was zero or negative.
    case notPositive
}

/// Writes one boundary.
enum PageBoundaryWrite: StoreStatement {
    /// Inserts or replaces the token on an item.
    case upsert

    /// The sequence, the item's key and the token.
    typealias Bindings = Parameters<SequenceID, OrderKey, String>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO timeline_page_boundary (sequence_id, order_key, token) VALUES (?1, ?2, ?3)
        ON CONFLICT (sequence_id, order_key) DO UPDATE SET token = excluded.token
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per page and per spaced sync batch.
    var heat: StatementHeat { .hot }
}

/// The newest boundary key below an item.
enum PageBoundaryNewestQuery: StoreQuery {
    /// Below a key.
    case below

    /// The sequence and the key.
    typealias Bindings = Parameters<SequenceID, OrderKey>
    /// The boundary's key.
    typealias Row = OrderKey

    /// The SQL.
    var sql: StaticString {
        "SELECT order_key FROM timeline_page_boundary WHERE sequence_id = ?1 AND order_key < ?2 ORDER BY order_key DESC LIMIT 1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per sync batch.
    var heat: StatementHeat { .hot }
}

/// Counts the items from a boundary's item up to an item, up to a limit.
enum PageBoundarySpanQuery: StoreQuery {
    /// From the lower key (included) to the upper key (excluded).
    case between

    /// The sequence, the lower key, the upper key and the limit.
    typealias Bindings = Parameters<SequenceID, OrderKey, OrderKey, Int64>
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT count(*) FROM (SELECT 1 FROM timeline_item WHERE sequence_id = ?1 AND order_key >= ?2 AND order_key < ?3 LIMIT ?4)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per sync batch; bounded by the limit.
    var heat: StatementHeat { .hot }
}

/// Drops a sequence's boundaries.
enum PageBoundaryDropSequence: StoreStatement {
    /// Every boundary of one sequence.
    case all

    /// The sequence.
    typealias Bindings = SequenceID

    /// The SQL.
    var sql: StaticString { "DELETE FROM timeline_page_boundary WHERE sequence_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per folded island.
    var heat: StatementHeat { .hot }
}
