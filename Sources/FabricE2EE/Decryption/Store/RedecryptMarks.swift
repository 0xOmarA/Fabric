internal import FabricCore
package import FabricStore

/// The repository of `redecrypt_mark` (EI 1.5, 1.20, backbone 2.3): sessions whose waiting events a delivering
/// transaction could not all decrypt within its 200-event budget, drained by the `e2ee.redecrypt` job.
///
/// One mark per session keeps the most urgent priority of its waiting events; marks drain by priority, then
/// age. Mark writes are bookkeeping: no projection reads them.
///
/// ```swift
/// try RedecryptMarks.mark(session, priority: .notifyCandidate, in: &txn)
/// let next = try RedecryptMarks.next(limit: 4, in: txn)
/// ```
package enum RedecryptMarks {
    /// Marks `session`, keeping the more urgent priority if it is already marked.
    static func mark(_ session: MegolmSessionId, priority: RedecryptPriority, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try txn.execute(MarkUpsert.upsert, Parameters(session.rawValue, priority), effect: .bookkeeping)
    }

    /// The most urgent marked sessions, at most `limit`.
    static func next<Source: CryptoStateSource & ~Copyable>(limit: Int, in source: borrowing Source) throws(StoreFailure)
        -> [MegolmSessionId]
    {
        try source.query(MarkQuery.next, Int64(limit)).compactMap { try? MegolmSessionId($0) }
    }

    /// Removes the mark of `session`.
    static func remove(_ session: MegolmSessionId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(MarkDelete.one, session.rawValue, effect: .bookkeeping)
    }

    /// How many sessions are marked.
    package static func count<Source: CryptoStateSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure)
        -> Int64
    {
        try source.query(MarkCount.all, NoBindings()).first ?? 0
    }
}

/// Marks one session.
private enum MarkUpsert {
    /// The upsert at this commit.
    /// Session and priority.
    static let upsert: some StoreStatement<Parameters<String, RedecryptPriority>> = E2EEModule.statement(
        """
        INSERT INTO redecrypt_mark (session_id, priority, marked_seq)
        VALUES (?1, ?2, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        ON CONFLICT (session_id) DO UPDATE SET priority = min(priority, excluded.priority)
        """
    )
}

/// The next marks in drain order.
private enum MarkQuery {
    /// Most urgent first.
    /// Binds the limit.
    static let next: some StoreQuery<Int64, String> = E2EEModule.query(
        "SELECT session_id FROM redecrypt_mark ORDER BY priority, marked_seq, session_id LIMIT ?"
    )
}

/// Deletes one mark.
private enum MarkDelete {
    /// Binds the session.
    static let one: some StoreStatement<String> = E2EEModule.statement("DELETE FROM redecrypt_mark WHERE session_id = ?")
}

/// Counts the marks.
private enum MarkCount {
    /// Every mark.
    static let all: some StoreQuery<NoBindings, Int64> = E2EEModule.query("SELECT count(*) FROM redecrypt_mark")
}
