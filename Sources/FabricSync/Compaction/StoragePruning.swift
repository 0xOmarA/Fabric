internal import FabricStore

/// The pruning chunk of a compaction run (DC 16 table): negative fetch-by-ID records older than the policy's
/// commits, and the `space_hierarchy_cache` pages of spaces the user no longer joins.
///
/// Both deletions are bounded per chunk and keyed by what makes a row dead, so a chunk never reads a live row twice:
/// a negative record is `notFound` or `forbidden` and was written at least `negativeFetchCommits` commits ago (a
/// `failing` record is still being retried and stays); a cached page belongs to a space whose `room_meta` says the
/// user left it or was banned from it. Pages of spaces the user never joined stay: the cache exists for them (DC 9.6
/// "Unjoined intermediates": an unjoined subspace's rooms, a space being previewed or invited to), and the store
/// knowing nothing of a space, or knowing only an invite or a knock, says nothing about whether its pages are still
/// read.
enum StoragePruning {
    /// Deletes one chunk of each kind; `finished` when neither had anything left.
    static func pruneChunk(commit: Int64, policy: CompactionPolicy, in txn: inout WriteTransaction) throws(StoreFailure) -> ChunkWork {
        let rows = Int64(policy.rowsPerChunk)
        let before = try changes(in: txn)
        try txn.execute(PruneStatement.negativeFetches, Parameters(commit &- policy.negativeFetchCommits, rows), effect: .bookkeeping)
        try txn.execute(SpacePagePrune.noLongerJoined, Parameters(OwnMembership.left, OwnMembership.banned, rows), effect: .bookkeeping)
        let deleted = try changes(in: txn) &- before
        return deleted > 0 ? .worked(Int(clamping: deleted)) : .finished
    }

    /// The connection's running count of changed rows.
    private static func changes(in txn: borrowing WriteTransaction) throws(StoreFailure) -> Int64 {
        try txn.query(TotalChangesQuery.current, NoBindings()).first ?? 0
    }
}

/// The deletion of old negative fetch records.
enum PruneStatement: StoreStatement {
    /// Negative fetch records written at or before a commit, at most a count.
    case negativeFetches

    /// A commit and a row count.
    typealias Bindings = Parameters<Int64, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        DELETE FROM event_fetch WHERE (room_nid, event_id) IN (
          SELECT room_nid, event_id FROM event_fetch WHERE outcome IN (2, 3) AND recorded_commit <= ?1 LIMIT ?2)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The deletion of cached hierarchy pages of spaces the user no longer joins.
enum SpacePagePrune: StoreStatement {
    /// Pages of spaces whose own membership is one of two codes (left, banned), at most a count.
    case noLongerJoined

    /// The two membership codes and a row count.
    typealias Bindings = Parameters<OwnMembership, OwnMembership, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        DELETE FROM space_hierarchy_cache WHERE (space_room_id, page) IN (
          SELECT c.space_room_id, c.page FROM space_hierarchy_cache AS c
          JOIN room_ref AS r ON r.room_id = c.space_room_id
          JOIN room_meta AS m ON m.room_nid = r.room_nid
          WHERE m.own_membership IN (?1, ?2) LIMIT ?3)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The connection's running count of changed rows.
enum TotalChangesQuery: StoreQuery {
    /// Now.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT total_changes()" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
