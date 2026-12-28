internal import FabricCore
internal import FabricStore

// The statements over `space_hierarchy_cache` (DC 3.4 schema, 9.6). Every statement reaches its rows through
// the primary key (space, page); a space holds a handful of pages.

/// Cached pages of a space hierarchy.
enum SpaceHierarchySQL {
    /// The cached pages of one space, first page first.
    /// Binds the space.
    static let page: some StoreQuery<RoomId, HierarchyPageRow> = SyncModule.query(
        "SELECT page, body, fetched_commit FROM space_hierarchy_cache WHERE space_room_id = ? ORDER BY page"
    )

    /// A child link newer than the first page invalidates the ordering and continuation of the whole walk.
    /// Include the root even when its previous hierarchy was empty.
    static let newerLink: some StoreQuery<Parameters<RoomId, Int64>, RoomNid> = SyncModule.query(
        """
        SELECT room_nid FROM room_state
        WHERE type = 'm.space.child' AND written_commit > ?2
          AND room_nid IN (
            SELECT room_nid FROM room_ref WHERE room_id = ?1
            UNION ALL
            SELECT room_nid FROM space_closure WHERE space_nid = (SELECT room_nid FROM room_ref WHERE room_id = ?1)
          )
        LIMIT 1
        """
    )

    /// Writes or replaces one page, stamped with the commit of the running transaction.
    /// Space, page, body.
    /// The writer advances `commit_seq` by one when this transaction commits, so `commit_seq + 1` is
    /// the commit that stores the page.
    static let upsertPage: some StoreStatement<Parameters<RoomId, Int64, [UInt8]>> = SyncModule.statement(
        """
        INSERT INTO space_hierarchy_cache (space_room_id, page, body, fetched_commit)
        VALUES (?1, ?2, ?3, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        ON CONFLICT (space_room_id, page) DO UPDATE SET body = excluded.body, fetched_commit = excluded.fetched_commit
        """
    )

    /// Deletes the pages of one space after a page.
    /// Every page numbered above the bound.
    /// Space and the last page kept.
    static let trimPagesAfter: some StoreStatement<Parameters<RoomId, Int64>> = SyncModule.statement(
        "DELETE FROM space_hierarchy_cache WHERE space_room_id = ? AND page > ?"
    )
}

/// One stored page.
struct HierarchyPageRow: Sendable, SQLRowDecodable {
    let page: Int64
    /// The response bytes as received.
    let body: [UInt8]
    /// The commit that stored them.
    let fetched: CommitSeq

    /// Decodes `page, body, fetched_commit`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        page = try row.int64(0)
        body = try row.blob(1)
        fetched = try StoredCommit.decode(row, 2)
    }
}
