package import FabricStore

/// The account store's size as SQLite counts it (DC 16): pages in the file, pages on the freelist, and the page size.
///
/// The budget compares the live bytes (pages holding data), not the file: pages an eviction freed stay in the file
/// until the vacuum chunks return them, and counting them would make the job evict more to pay for space it has
/// already released. Reads are three pragmas of the database header, so asking costs nothing on every commit.
///
/// ```swift
/// let space = try StoreSpace.measure(in: snapshot)
/// if space.live > budget { ... }
/// ```
package struct StoreSpace: Sendable, Equatable {
    /// Pages in the database file.
    package let pages: Int64
    /// Pages on the freelist.
    package let freePages: Int64
    /// Bytes per page.
    package let pageSize: Int64

    /// A measurement from its parts.
    package init(pages: Int64, freePages: Int64, pageSize: Int64) {
        self.pages = max(pages, 0)
        self.freePages = min(max(freePages, 0), max(pages, 0))
        self.pageSize = max(pageSize, 0)
    }

    /// The database file's size.
    package var file: StoreBytes {
        StoreBytes(clamping: pages.multipliedReportingOverflow(by: pageSize).partialValue)
    }

    /// The bytes of pages that hold data.
    package var live: StoreBytes {
        StoreBytes(clamping: (pages &- freePages).multipliedReportingOverflow(by: pageSize).partialValue)
    }

    /// The bytes of free pages.
    package var free: StoreBytes {
        StoreBytes(clamping: freePages.multipliedReportingOverflow(by: pageSize).partialValue)
    }

    /// Whether the freelist exceeds 10% of the file, the point at which a vacuum chunk runs (DC 16 "Free pages").
    var needsVacuum: Bool {
        freePages > 0 && freePages.multipliedReportingOverflow(by: 10).partialValue > pages
    }

    /// The store's size in a snapshot.
    package static func measure(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> StoreSpace {
        StoreSpace(
            pages: try snapshot.query(StoreSpaceQuery.pageCount, NoBindings()).first ?? 0,
            freePages: try snapshot.query(StoreSpaceQuery.freelistCount, NoBindings()).first ?? 0,
            pageSize: try snapshot.query(StoreSpaceQuery.pageSize, NoBindings()).first ?? 0)
    }

    /// The store's size as the writing transaction sees it, its own deletions included.
    package static func measure(in txn: borrowing WriteTransaction) throws(StoreFailure) -> StoreSpace {
        StoreSpace(
            pages: try txn.query(StoreSpaceQuery.pageCount, NoBindings()).first ?? 0,
            freePages: try txn.query(StoreSpaceQuery.freelistCount, NoBindings()).first ?? 0,
            pageSize: try txn.query(StoreSpaceQuery.pageSize, NoBindings()).first ?? 0)
    }

    /// Returns up to 2,000 free pages to the file system (DC 16 "Free pages"); runs inside a compaction chunk, which
    /// `auto_vacuum = INCREMENTAL` (set at creation, DC 2.1) allows.
    static func vacuumChunk(in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(StoreSpaceVacuum.chunk, NoBindings(), effect: .bookkeeping)
    }
}

/// The header pragmas of the store's size.
enum StoreSpaceQuery: StoreQuery {
    /// Pages in the file.
    case pageCount
    /// Pages on the freelist.
    case freelistCount
    /// Bytes per page.
    case pageSize

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .pageCount: "PRAGMA page_count"
        case .freelistCount: "PRAGMA freelist_count"
        case .pageSize: "PRAGMA page_size"
        }
    }
    /// `sync`, reading the database header.
    var module: SchemaModuleID { .sync }
}

/// One incremental vacuum step.
enum StoreSpaceVacuum: StoreStatement {
    /// 2,000 pages.
    case chunk

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "PRAGMA incremental_vacuum(2000)" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
