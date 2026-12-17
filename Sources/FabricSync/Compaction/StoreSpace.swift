package import FabricStore

/// The account store's size as SQLite counts it (DC 16): pages in the file, pages on the freelist, and the page size.
package struct StoreSpace: Sendable, Equatable {
    /// Pages in the database file.
    package let pages: Int64
    /// Pages on the freelist.
    package let freePages: Int64
    /// Bytes per page.
    package let pageSize: Int64

    package init(pages: Int64, freePages: Int64, pageSize: Int64) {
        self.pages = max(pages, 0)
        self.freePages = min(max(freePages, 0), max(pages, 0))
        self.pageSize = max(pageSize, 0)
    }

    /// Bytes on pages in use. The largest supported SQLite file fits in Int64.
    package var live: Int64 { max(0, (pages - freePages).multipliedReportingOverflow(by: pageSize).partialValue) }

    /// Whether the freelist exceeds 10% of the file, the point at which a vacuum chunk runs (DC 16 "Free pages").
    var needsVacuum: Bool {
        freePages > 0 && freePages.multipliedReportingOverflow(by: 10).partialValue > pages
    }

    /// The store's size.
    package static func measure<Store: ReadableTransaction & ~Copyable>(in store: borrowing Store) throws(StoreFailure) -> StoreSpace {
        StoreSpace(
            pages: try store.query(StoreSpaceQuery.pageCount, NoBindings()).first ?? 0,
            freePages: try store.query(StoreSpaceQuery.freelistCount, NoBindings()).first ?? 0,
            pageSize: try store.query(StoreSpaceQuery.pageSize, NoBindings()).first ?? 0)
    }

    /// Returns up to 2,000 free pages to the file system (DC 16 "Free pages"); runs inside a compaction chunk, which
    /// `auto_vacuum = INCREMENTAL` (set at creation, DC 2.1) allows.
    static func vacuumChunk(in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(storeSpaceVacuum, NoBindings(), effect: .bookkeeping)
    }
}

/// The header pragmas of the store's size.
/// Reads the database header.
enum StoreSpaceQuery: StoreQuery, SyncStatement {
    case pageCount
    case freelistCount
    /// Bytes per page.
    case pageSize

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    var sql: StaticString {
        switch self {
        case .pageCount: "PRAGMA page_count"
        case .freelistCount: "PRAGMA freelist_count"
        case .pageSize: "PRAGMA page_size"
        }
    }
}

/// One incremental vacuum step.
/// 2,000 pages.
private let storeSpaceVacuum: some StoreStatement<NoBindings> = SyncModule.statement("PRAGMA incremental_vacuum(2000)")
