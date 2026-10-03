internal import FabricCore
internal import FabricStore

// The statements over `space_hierarchy_cache` (DC 3.4 schema, 9.6). Every statement reaches its rows through
// the primary key (space, page); a space holds a handful of pages.

/// The cached pages of one space, first page first.
enum HierarchyPageQuery: StoreQuery {
    /// By space.
    case ofSpace

    /// The space.
    typealias Bindings = RoomId
    /// One page.
    typealias Row = HierarchyPageRow

    /// The SQL.
    var sql: StaticString { "SELECT page, body, fetched_commit FROM space_hierarchy_cache WHERE space_room_id = ? ORDER BY page" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes or replaces one page, stamped with the commit of the running transaction.
enum HierarchyPageUpsert: StoreStatement {
    /// The upsert.
    case row

    /// Space, page, body.
    typealias Bindings = Parameters<RoomId, Int64, [UInt8]>

    /// The SQL; the writer advances `commit_seq` by one when this transaction commits, so `commit_seq + 1` is
    /// the commit that stores the page.
    var sql: StaticString {
        """
        INSERT INTO space_hierarchy_cache (space_room_id, page, body, fetched_commit)
        VALUES (?1, ?2, ?3, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        ON CONFLICT (space_room_id, page) DO UPDATE SET body = excluded.body, fetched_commit = excluded.fetched_commit
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Deletes the pages of one space after a page.
enum HierarchyPageTrim: StoreStatement {
    /// Every page numbered above the bound.
    case after

    /// Space and the last page kept.
    typealias Bindings = Parameters<RoomId, Int64>

    /// The SQL.
    var sql: StaticString { "DELETE FROM space_hierarchy_cache WHERE space_room_id = ? AND page > ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One stored page.
struct HierarchyPageRow: Sendable, SQLRowDecodable {
    /// The page number.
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
