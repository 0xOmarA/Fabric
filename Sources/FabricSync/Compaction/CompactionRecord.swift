package import FabricStore

/// The compaction job's durable record (`compaction_state`, DC 16): when the last run finished, whether it ended over
/// budget, whether its WAL checkpoint was deferred, and the user's storage settings.
///
/// An absent row means a store whose job has never finished a run: no over-budget size, nothing deferred and the
/// default settings. Only the job's last chunk and the storage-settings command write the row.
///
/// ```swift
/// let record = try CompactionRecord.read(in: snapshot)
/// if case .overBudget(let reached, _) = record.budget { ... }
/// ```
package struct CompactionRecord: Sendable, Equatable {
    /// The commit at which the last run finished; 0 before the first run.
    package let lastRunCommit: Int64
    /// How the last run ended against the budget.
    package let budget: BudgetStanding
    /// How the last `wal_checkpoint(TRUNCATE)` ended.
    package let checkpoint: CheckpointStanding
    /// The user's storage settings.
    package let settings: StorageSettings

    /// The record of a store whose job never ran.
    package static let initial = CompactionRecord(
        lastRunCommit: 0, budget: .withinBudget, checkpoint: .current, settings: .defaults)

    /// A record from its parts.
    package init(lastRunCommit: Int64, budget: BudgetStanding, checkpoint: CheckpointStanding, settings: StorageSettings) {
        self.lastRunCommit = lastRunCommit
        self.budget = budget
        self.checkpoint = checkpoint
        self.settings = settings
    }

    /// The record in a snapshot.
    package static func read(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> CompactionRecord {
        try snapshot.query(CompactionStateQuery.row, NoBindings()).first ?? .initial
    }

    /// The record as the writing transaction sees it.
    package static func read(in txn: borrowing WriteTransaction) throws(StoreFailure) -> CompactionRecord {
        try txn.query(CompactionStateQuery.row, NoBindings()).first ?? .initial
    }

    /// Writes the record; no projection reads it, so it marks nothing (settings read it on demand).
    func write(in txn: inout WriteTransaction) throws(StoreFailure) {
        let over: OverBudgetColumns =
            switch budget {
            case .withinBudget: OverBudgetColumns(bytes: nil, commit: nil)
            case .overBudget(let reached, let commit): OverBudgetColumns(bytes: reached.value, commit: commit)
            }
        try txn.execute(
            CompactionStateWrite.upsert,
            Parameters(lastRunCommit, over.bytes, over.commit, checkpoint, settings.budget.value, settings.encryptedHistory),
            effect: .bookkeeping)
    }

    /// The same record with other settings (the storage-settings command).
    func with(_ settings: StorageSettings) -> CompactionRecord {
        CompactionRecord(lastRunCommit: lastRunCommit, budget: budget, checkpoint: checkpoint, settings: settings)
    }
}

/// How the last compaction run ended against the store budget (DC 16). Over budget is not a storage health state: it
/// is read through `StorageReport` and shown in settings with the per-class breakdown (BB storage health, CR-W12-20).
package enum BudgetStanding: Sendable, Equatable {
    /// Under budget, or no run has ended over it.
    case withinBudget
    /// Nothing more was evictable: the store stayed at `reached` bytes after the run that finished at `commit`.
    /// The budget trigger fires again only once the store has grown 5% past it (or after the periodic commits).
    case overBudget(reached: StoreBytes, commit: Int64)
}

extension CompactionRecord: SQLRowDecodable {
    /// Decodes `last_run_commit, over_budget_bytes, over_budget_commit, checkpoint, budget_bytes, encrypted_history`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        lastRunCommit = try row.int64(0)
        switch (try row.optionalInt64(1), try row.optionalInt64(2)) {
        case (.some(let bytes), .some(let commit)):
            budget = .overBudget(reached: try Self.bytes(bytes, column: "over_budget_bytes"), commit: commit)
        case (.none, .none):
            budget = .withinBudget
        case (.some, .none), (.none, .some):
            throw .corruptRow(RowLocation(module: .sync, column: "compaction_state.over_budget_commit", defect: .outOfRange))
        }
        checkpoint = try row.code(CheckpointStanding.self, 3)
        settings = StorageSettings(
            budget: try Self.bytes(try row.int64(4), column: "budget_bytes"), encryptedHistory: try row.code(EncryptedHistoryRetention.self, 5))
    }

    /// A stored byte count; a negative one is a corrupt row.
    private static func bytes(_ value: Int64, column: String) throws(StoreFailure) -> StoreBytes {
        do {
            return try StoreBytes(value)
        } catch {
            throw .corruptRow(RowLocation(module: .sync, column: "compaction_state.\(column)", defect: .outOfRange))
        }
    }
}

/// The over-budget columns, both present or both absent (the table's `CHECK`).
private struct OverBudgetColumns {
    /// `over_budget_bytes`.
    let bytes: Int64?
    /// `over_budget_commit`.
    let commit: Int64?
}

/// Reads the record.
enum CompactionStateQuery: StoreQuery {
    /// The one row.
    case row

    /// No parameters.
    typealias Bindings = NoBindings
    /// The record.
    typealias Row = CompactionRecord

    /// The SQL.
    var sql: StaticString {
        """
        SELECT last_run_commit, over_budget_bytes, over_budget_commit, checkpoint, budget_bytes, encrypted_history
        FROM compaction_state WHERE id = 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes the record.
enum CompactionStateWrite: StoreStatement {
    /// Inserts or replaces the row.
    case upsert

    /// Last run commit, over-budget bytes and commit, checkpoint, budget, encrypted history.
    typealias Bindings = Parameters<Int64, Int64?, Int64?, CheckpointStanding, Int64, EncryptedHistoryRetention>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO compaction_state (id, last_run_commit, over_budget_bytes, over_budget_commit, checkpoint, budget_bytes,
                                      encrypted_history)
        VALUES (1, ?1, ?2, ?3, ?4, ?5, ?6)
        ON CONFLICT (id) DO UPDATE SET last_run_commit = excluded.last_run_commit,
          over_budget_bytes = excluded.over_budget_bytes, over_budget_commit = excluded.over_budget_commit,
          checkpoint = excluded.checkpoint, budget_bytes = excluded.budget_bytes, encrypted_history = excluded.encrypted_history
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
