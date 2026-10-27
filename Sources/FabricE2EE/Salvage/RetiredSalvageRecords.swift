package import FabricCore
package import FabricStore

/// The repository of `retired_salvage` (EI 1.5, 1.11): the new store's progress through each retired store of the user.
///
/// The cursor (the source's last merged `session_nid`) is written in every chunk's transaction, and `done` (or
/// `unreadable`) in the transaction of the source's last chunk, so a kill, a yield or a failed chunk repeats from the
/// cursor, and a finished source never runs again.
///
/// ```swift
/// switch try RetiredSalvageRecords.progress(of: source, in: snapshot) {
/// case .notStarted: plan(after: 0)
/// case .running(let cursor, _): plan(after: cursor)
/// case .finished: skip()
/// }
/// ```
package enum RetiredSalvageRecords {
    /// Where the salvage of `source` stands.
    package static func progress(of source: AccountKey, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SalvageProgress {
        guard let row = try snapshot.query(SalvageRowQuery.bySource, source.rawValue).first else {
            return .notStarted
        }
        return row.progress
    }

    /// Records `source` at `cursor` in `state`, adding `merged` to its count.
    static func record(_ source: AccountKey, cursor: Int64, state: SalvageState, merged: Int64, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try txn.execute(SalvageUpsert.upsert, Parameters(source.rawValue, cursor, state, merged), effect: .bookkeeping)
    }
}

/// `retired_salvage.state` (EI 1.5).
package enum SalvageState: Int64, PersistedCode, CaseIterable, Sendable {
    /// Chunks remain, or the last one waits until no process may commit to the source.
    case running = 1
    /// Every session was merged and the pins copied.
    case done = 2
    /// The source can never be read; its history stays readable in the retired store.
    case unreadable = 3
}

/// Where one source's salvage stands.
package enum SalvageProgress: Sendable, Equatable {
    /// No chunk committed yet.
    case notStarted
    /// Chunks committed up to `after` (the source's last merged `session_nid`), `merged` sessions stored or improved.
    case running(after: Int64, merged: Int64)
    /// Finished in `state` (`done` or `unreadable`) after `merged` sessions.
    case finished(SalvageState, merged: Int64)
}

/// One stored row.
private struct SalvageRow: SQLRowDecodable, Sendable {
    /// Its progress.
    let progress: SalvageProgress

    /// Decodes `after_session, state, merged`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let after = try row.int64(0)
        let state = try row.code(SalvageState.self, 1)
        let merged = try row.int64(2)
        switch state {
        case .running: progress = .running(after: after, merged: merged)
        case .done, .unreadable: progress = .finished(state, merged: merged)
        }
    }
}

/// Reads one source's row.
private enum SalvageRowQuery: StoreQuery {
    /// By source.
    case bySource

    /// The source's account key.
    typealias Bindings = String
    /// The row.
    typealias Row = SalvageRow

    /// The SQL.
    var sql: StaticString { "SELECT after_session, state, merged FROM retired_salvage WHERE source_key = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Writes one source's row.
private enum SalvageUpsert: StoreStatement {
    /// Insert or advance.
    case upsert

    /// Source, cursor, state, merged in this chunk.
    typealias Bindings = Parameters<String, Int64, SalvageState, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO retired_salvage (source_key, after_session, state, merged) VALUES (?1, ?2, ?3, ?4)
        ON CONFLICT (source_key) DO UPDATE SET after_session = ?2, state = ?3, merged = merged + ?4
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
