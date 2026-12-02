package import FabricStore

/// Carries over retained, readable highlight history in fenced chunks. The ledger never recorded enough receipt
/// evidence to infer a new unread badge for these rows, so this import gives them a read baseline.
package struct ActivityHistoryMigration: DataMigration {
    package static let id = DataMigrationJobID("notify.activityHistory")
    package static let readiness = DataJobReadiness.consumersCorrectMeanwhile
    private static let batch: Int64 = 250

    package init() {}

    package func estimateTotal(in txn: borrowing WriteTransaction) throws(StoreFailure) -> Int64 {
        try txn.query(ActivityHistoryCount.all, NoBindings()).first ?? 0
    }

    package func migrateChunk(after cursor: MigrationCursor, in txn: inout WriteTransaction) throws(StoreFailure) -> DataMigrationChunk {
        let previous: Int64
        if case .after(let key) = cursor.key { previous = key } else { previous = 0 }
        let records = try txn.query(ActivityHistoryPage.next, Parameters(previous, Self.batch + 1))
        let batch = records.prefix(Int(Self.batch))
        guard let last = batch.last else { return .finished(processed: 0) }
        try ActivityHistoryImport.publish(after: previous, through: last, in: &txn)
        let count = Int64(batch.count)
        if records.count == batch.count { return .finished(processed: count) }
        return .advanced(to: MigrationCursor(after: last), processed: count)
    }
}

private enum ActivityHistoryCount: StoreQuery {
    case all
    typealias Bindings = NoBindings
    typealias Row = Int64
    var module: SchemaModuleID { .notify }
    var sql: StaticString {
        """
        SELECT count(*) FROM notify_history AS h WHERE kind = 1
          AND NOT EXISTS (SELECT 1 FROM activity_occurrence AS a WHERE a.occurrence_id = h.event_id)
        """
    }
}

private enum ActivityHistoryPage: StoreQuery {
    case next
    typealias Bindings = Parameters<Int64, Int64>
    typealias Row = Int64
    var module: SchemaModuleID { .notify }
    var sql: StaticString {
        """
        SELECT record_id FROM notify_history AS h WHERE record_id > ?1 AND kind = 1
          AND NOT EXISTS (SELECT 1 FROM activity_occurrence AS a WHERE a.occurrence_id = h.event_id)
        ORDER BY record_id LIMIT ?2
        """
    }
}

enum ActivityHistoryImport: StoreStatement {
    case rows
    typealias Bindings = Parameters<Int64, Int64, Int64>
    var module: SchemaModuleID { .notify }

    /// Imports an accessible historical highlight range without producing new unread attention.
    static func publish(after previous: Int64, through last: Int64, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(rows, Parameters(previous, last, ActivityReasons.otherHighlight.rawValue), effect: .changes([.activityInbox: [.account]]))
    }

    var sql: StaticString {
        """
        INSERT INTO activity_occurrence (
          occurrence_id, room_nid, event_nid, target_nid, actor_nid, root_nid, reasons,
          origin_ts, group_key, membership_epoch, initially_unread, first_seen_commit
        )
        SELECT h.event_id, h.room_nid, e.event_nid, e.event_nid, e.sender_nid, root.event_nid,
          ?3, h.origin_ts, h.event_id, m.membership_epoch, 0, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1)
        FROM notify_history AS h
        JOIN room_meta AS m ON m.room_nid = h.room_nid AND m.own_membership = 1
        JOIN event_ref AS ref ON ref.event_id = h.event_id
        JOIN event AS e ON e.event_nid = ref.event_nid AND e.room_nid = h.room_nid AND e.redaction = 1
        LEFT JOIN event_ref AS root ON root.event_id = h.thread_root_id AND root.room_nid = h.room_nid
        WHERE h.kind = 1 AND h.record_id > ?1 AND h.record_id <= ?2
          AND NOT EXISTS (SELECT 1 FROM ignored_user AS i WHERE i.user_nid = e.sender_nid)
        ON CONFLICT (occurrence_id) DO NOTHING
        """
    }
}
