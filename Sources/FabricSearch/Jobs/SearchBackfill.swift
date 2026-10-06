package import FabricCore
package import FabricStore
internal import FabricWork

/// Back-fill for coverage (DC 14.7): for rooms the user searched whose stored history does not reach the start,
/// FabricSearch writes `job_mark(job = searchBackfill, item = room)`; FabricSync's `gapPrefetch` job turns each mark
/// into `PaginationDemand.searchBackfill(room)`, newest gaps first, under the `maintenance` profile, and the
/// projection indexes each page inline. Back-fill is `appOnly`: the agent never paginates for search.
///
/// A mark's item is the room ID's UTF-8 bytes, the encoding `JobMarks` documents for room items, so the two
/// targets agree without importing each other (DC 1.3).
///
/// ```swift
/// try await writer.write(.job(SearchBackfill.job, trace), context: context) { txn in
///     try SearchBackfill.markSearched(page.coverage, in: &txn)
/// }
/// ```
package enum SearchBackfill {
    /// `searchBackfill`.
    package static let job = JobName("searchBackfill")

    /// Marks every room of `coverage` whose history is `gapsRemain`; returns the rooms marked.
    @discardableResult
    package static func markSearched(_ coverage: [RoomId: SearchCoverage], in txn: inout WriteTransaction) throws(StoreFailure)
        -> [RoomId]
    {
        let rooms = coverage.filter { $0.value.history == .gapsRemain }.keys.sorted { $0.rawValue < $1.rawValue }
        for room in rooms {
            try JobMarks.add(job: job, item: Array(room.rawValue.utf8), priority: MarkPriority(0), in: &txn)
        }
        return rooms
    }
}

/// The idle compaction step of the message index (DC 14.4 "FTS merge", 16): one `merge` of 500 pages, run by the
/// compaction job when the app is idle; FTS5's automerge stays on for the writes in between.
package enum SearchCompaction {
    /// Runs one merge step of `search_fts`.
    package static func mergeStep(in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(IndexMaintenance.merge, NoBindings(), effect: .bookkeeping)
    }
}
