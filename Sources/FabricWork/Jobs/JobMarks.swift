package import FabricStore

/// Durable work marks of deferred jobs that own no dedicated table (`job_mark`, DC 5.1).
///
/// A producer adds a mark in the transaction that creates the work; the job's chunk reads the most urgent marks
/// in `prepareChunk` and removes them in `commit`. Mark writes are bookkeeping: no projection reads them.
///
/// ```swift
/// try JobMarks.add(job: RecountJob.name, item: Array(room.rawValue.utf8), priority: MarkPriority(0), in: &txn)
/// ```
package enum JobMarks {
    /// Adds a mark, keeping the more urgent priority if the item is already marked.
    package static func add(job: JobName, item: [UInt8], priority: MarkPriority, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try txn.execute(JobMarkStatement.upsert, Parameters(job.rawValue, item, priority.value), effect: .bookkeeping)
    }

    /// The most urgent marks of a job, at most `limit`.
    package static func next(job: JobName, limit: Int, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> [JobMark]
    {
        try snapshot.query(JobMarkQuery.next, Parameters(job.rawValue, Int64(limit)))
    }

    /// The most urgent marks of a job inside a write transaction (a commit re-reading its marks).
    package static func next(job: JobName, limit: Int, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> [JobMark]
    {
        try txn.query(JobMarkQuery.next, Parameters(job.rawValue, Int64(limit)))
    }

    /// Removes a drained mark, recording `effect` (bookkeeping unless the job's work is marking a scope changed, so
    /// that projections recompute it in the same transaction).
    package static func remove(job: JobName, item: [UInt8], effect: StatementEffect = .bookkeeping, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try txn.execute(JobMarkDeleteStatement.delete, Parameters(job.rawValue, item), effect: effect)
    }
}

/// One work mark.
package struct JobMark: SQLRowDecodable, Sendable, Hashable {
    /// The job-defined item key.
    package let item: [UInt8]
    /// Its urgency within the job.
    package let priority: MarkPriority

    /// Decodes `item, priority`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        item = try row.blob(0)
        priority = MarkPriority(try row.int64(1))
    }
}

/// The urgency of one mark within its job; lower drains first (for example notify candidates before the
/// rest, EI 1.20).
package struct MarkPriority: Sendable, Hashable, Comparable {
    /// The stored value.
    package let value: Int64

    /// A priority value.
    package init(_ value: Int64) {
        self.value = value
    }

    /// Orders by value.
    package static func < (lhs: MarkPriority, rhs: MarkPriority) -> Bool { lhs.value < rhs.value }
}
