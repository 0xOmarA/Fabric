package import FabricAPI
package import FabricCore
internal import FabricJSON
package import FabricStore

/// The `/hierarchy` cache of DC 9.6 "Unjoined intermediates": the pages of `GET /rooms/{roomId}/hierarchy`
/// for a space, stored in `space_hierarchy_cache` with the commit that fetched them, so the space browser can
/// show subspaces the user has not joined, and the rooms below them, without asking the server every time.
///
/// Rules:
/// - A more recent child link anywhere in the local subtree restarts the page chain. A response
///   that raced a link change cannot overwrite the newer state.
/// - Opening a space (`open`) serves its cached pages and refetches each page that is stale (stored more than
///   10,000 commits ago, `SpaceHierarchyStaleness`) or unreadable, in page order: page `n` is fetched with page
///   `n - 1`'s `next_batch` as `from`. A space with no cached first page fetches it.
/// - Scrolling past the last page (`loadMore`) fetches the next page with the last page's `next_batch`.
/// - When the server answers a request that carries `from` with `M_INVALID_PARAM` (the token expired or the
///   server no longer knows it), pagination restarts from the first page: the first page is refetched and
///   every later page is discarded in the same transaction.
///
/// Every request is a read through `RequestSender` (the `fetch` class), and every page is written in its own
/// fenced transaction (origin `.job(spaceHierarchy)`), as bookkeeping no projection reads. The cache never
/// changes the space graph: `SpaceGraph` reads only the state of joined spaces.
///
/// ```swift
/// let hierarchy = SpaceHierarchyCache(sender: coordinator, account: key, writer: writer, readers: readers, time: .system)
/// let pages = try await hierarchy.open(space, trace: .random())
/// let more = try await hierarchy.loadMore(space, trace: .random())
/// ```
package struct SpaceHierarchyCache: Sendable {
    /// The origin of the cache's transactions.
    package static let job = JobName("spaceHierarchy")

    /// The coordinator.
    private let sender: any RequestSender
    /// The account the requests are sent for.
    private let scope: RequestScope
    /// The store's writer.
    private let writer: FencedWriter
    /// The store's readers.
    private let readers: ReaderPool
    /// The `limit` of every request.
    private let pageSize: SpaceHierarchyPageSize
    /// When a cached page is refetched on open.
    private let staleness: SpaceHierarchyStaleness
    /// The process's clocks: every commit's `now` is their continuous reading (backbone 3.7).
    private let time: TimeSource

    /// A cache of `account`'s store that fetches pages of `pageSize` rooms through `sender` and commits on `time`'s
    /// continuous clock.
    package init(
        sender: any RequestSender, account: AccountKey, writer: FencedWriter, readers: ReaderPool, time: TimeSource,
        pageSize: SpaceHierarchyPageSize = .standard
    ) {
        self.sender = sender
        scope = .account(account)
        self.writer = writer
        self.readers = readers
        self.time = time
        self.pageSize = pageSize
        staleness = .standard
    }

    /// The pages of `space` for the space browser: the cached pages, with every stale or unreadable page
    /// refetched, or the first page fetched when none is cached.
    package func open(_ space: RoomId, trace: TraceID) async throws(SpaceHierarchyFailure) -> SpaceHierarchyPages {
        let stored = try await storedPages(of: space)
        var kept: [SpaceHierarchyPage] = []
        for cached in stored.pages {
            guard let position = Self.position(after: kept) else {
                break
            }
            switch cached.freshness(at: stored.current, staleness: staleness) {
            case .fresh(let page):
                kept.append(page)
            case .stale:
                switch try await fetch(space, page: cached.number, at: position, since: stored.current, trace: trace) {
                case .stored(let page): kept.append(page)
                case .tokenRejected: return try await restart(space, since: stored.current, trace: trace)
                }
            }
        }
        guard let last = kept.last else {
            return try await restart(space, since: stored.current, trace: trace)
        }
        if kept.count < stored.rowCount {
            try await discard(space, after: last.number, trace: trace)
        }
        return SpaceHierarchyPages(space: space, pages: kept)
    }

    /// The pages of `space` with the next page appended, fetched with the last cached page's `next_batch`;
    /// unchanged when the last page has none, and the first page alone after a restart.
    package func loadMore(_ space: RoomId, trace: TraceID) async throws(SpaceHierarchyFailure) -> SpaceHierarchyPages {
        let stored = try await storedPages(of: space)
        let readable = stored.pages.map(\.page).prefix { $0 != nil }.compactMap(\.self)
        guard let last = readable.last else {
            return try await restart(space, since: stored.current, trace: trace)
        }
        guard case .more(let token) = last.continuation else {
            return SpaceHierarchyPages(space: space, pages: readable)
        }
        switch try await fetch(space, page: Int64(readable.count), at: .after(token), since: stored.current, trace: trace) {
        case .stored(let page): return SpaceHierarchyPages(space: space, pages: readable + [page])
        case .tokenRejected: return try await restart(space, since: stored.current, trace: trace)
        }
    }

    /// Fetches the first page, stores it as page 0 and discards every later page in the same transaction.
    private func restart(_ space: RoomId, since: CommitSeq, trace: TraceID) async throws(SpaceHierarchyFailure) -> SpaceHierarchyPages {
        let received: Received<SpaceHierarchyResponseBytes>
        do {
            received = try await request(space, from: nil, trace: trace)
        } catch {
            throw .network(error)
        }
        return SpaceHierarchyPages(space: space, pages: [try await store(received, of: space, as: 0, tail: .discarded, since: since, trace: trace)])
    }

    /// Fetches the page at `position` and stores it as page `number`, keeping the pages after it unless it is
    /// the last page. A refused `from` token is reported, not thrown, so the caller restarts.
    private func fetch(_ space: RoomId, page number: Int64, at position: HierarchyPosition, since: CommitSeq, trace: TraceID)
        async throws(SpaceHierarchyFailure) -> HierarchyFetch
    {
        let received: Received<SpaceHierarchyResponseBytes>
        do {
            received = try await request(space, from: position.token, trace: trace)
        } catch {
            switch (error, position) {
            case (.rejected(.invalidParam, _), .after): return .tokenRejected
            default: throw .network(error)
            }
        }
        let tail: HierarchyTail =
            switch SpaceHierarchyContinuation(nextBatch: received.value.response.nextBatch) {
            case .more: .kept
            case .complete: .discarded
            }
        return .stored(try await store(received, of: space, as: number, tail: tail, since: since, trace: trace))
    }

    /// One page request through the coordinator.
    private func request(_ space: RoomId, from token: PaginationToken?, trace: TraceID)
        async throws(NetworkFailure) -> Received<SpaceHierarchyResponseBytes>
    {
        try await sender.read(
            SpaceHierarchyRequest(space: space, limit: pageSize, from: token), scope: scope,
            options: ReadOptions(base: SendOptions(priority: .userInitiated, trace: trace)))
    }

    /// Stores a received page as page `number` in one fenced transaction, with the pages after it deleted
    /// when `tail` says so; the page's `fetched` is the commit that stored it.
    private func store(
        _ received: Received<SpaceHierarchyResponseBytes>, of space: RoomId, as number: Int64, tail: HierarchyTail, since: CommitSeq, trace: TraceID
    ) async throws(SpaceHierarchyFailure) -> SpaceHierarchyPage {
        let context = pageContext(receivedAt: received.receivedAt)
        let bytes = received.value.bytes
        do {
            let committed = try await writer.write(.job(Self.job, trace), context: context) { txn throws(StoreFailure) in
                // A sync during the request must not stamp a pre-change response as newer than the link.
                guard try txn.query(SpaceHierarchySQL.newerLink, Parameters(space, since.value)).isEmpty else { return }
                try txn.execute(SpaceHierarchySQL.upsertPage, Parameters(space, number, bytes), effect: .bookkeeping)
                switch tail {
                case .kept: break
                case .discarded: try txn.execute(SpaceHierarchySQL.trimPagesAfter, Parameters(space, number), effect: .bookkeeping)
                }
            }
            return SpaceHierarchyPage(number: number, response: received.value.response, fetched: committed.record.commitSeq)
        } catch {
            throw .store(error)
        }
    }

    /// Deletes the pages of `space` numbered above `last`.
    private func discard(_ space: RoomId, after last: Int64, trace: TraceID) async throws(SpaceHierarchyFailure) {
        do {
            _ = try await writer.write(.job(Self.job, trace), context: trimContext()) { txn throws(StoreFailure) in
                try txn.execute(SpaceHierarchySQL.trimPagesAfter, Parameters(space, last), effect: .bookkeeping)
            }
        } catch {
            throw .store(error)
        }
    }

    /// The context of a commit that stores a page received at `receivedAt`: it begins at the continuous clock's
    /// current reading (backbone 3.7), so a page stored after the process clock jumped begins at the jumped instant.
    /// The commits are bookkeeping no projection reads, so the context is checked here rather than in a projection.
    package func pageContext(receivedAt: ContinuousClock.Instant) -> CommitContext {
        CommitContext(attention: .none, now: time.continuousNow, receivedAt: receivedAt)
    }

    /// The context of a commit that only discards pages: it applies no response, so it is received when it begins,
    /// at the continuous clock's current reading (backbone 3.7).
    package func trimContext() -> CommitContext {
        let now = time.continuousNow
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }

    /// The cached pages of `space` that continue each other from page 0, read in one snapshot with the
    /// snapshot's commit.
    private func storedPages(of space: RoomId) async throws(SpaceHierarchyFailure) -> StoredHierarchy {
        do {
            let read = try await readers.read { snapshot throws(StoreFailure) -> [HierarchyPageRow] in
                let pages = try snapshot.query(SpaceHierarchySQL.page, space)
                if let first = pages.first, try !snapshot.query(SpaceHierarchySQL.newerLink, Parameters(space, first.fetched.value)).isEmpty {
                    return []
                }
                return pages
            }
            return StoredHierarchy(rows: read.value, current: read.version.commitSeq)
        } catch {
            throw .store(error)
        }
    }

    /// Where the page after `pages` starts: the first page when there are none, the last page's token when it
    /// has one, and nowhere when the last page is the end.
    private static func position(after pages: [SpaceHierarchyPage]) -> HierarchyPosition? {
        guard let last = pages.last else {
            return .first
        }
        switch last.continuation {
        case .more(let token): return .after(token)
        case .complete: return nil
        }
    }
}

/// Where a page request starts.
private enum HierarchyPosition {
    /// The first page: no `from`.
    case first
    /// The page after the one whose `next_batch` this is.
    case after(PaginationToken)

    /// The `from` parameter.
    var token: PaginationToken? {
        switch self {
        case .first: nil
        case .after(let token): token
        }
    }
}

/// What one page request produced.
private enum HierarchyFetch {
    /// The page, stored.
    case stored(SpaceHierarchyPage)
    /// The server refused the `from` token with `M_INVALID_PARAM`: pagination restarts.
    case tokenRejected
}

/// Whether storing a page keeps the pages after it.
private enum HierarchyTail {
    /// Later pages stay: a refetched page keeps its successors, which the restart rule replaces if their
    /// tokens no longer work.
    case kept
    /// Later pages are deleted: the stored page is the last one, or a restart began a new chain.
    case discarded
}

/// The cached pages of one space that form a chain from page 0, with the commit of the snapshot.
private struct StoredHierarchy {
    /// The chain: rows numbered 0, 1, 2, ... until the first missing number.
    let pages: [CachedHierarchyPage]
    /// How many rows the space has, chained or not.
    let rowCount: Int
    /// The commit the snapshot reflects.
    let current: CommitSeq

    /// The chain of `rows` (ordered by page) read at `current`.
    init(rows: [HierarchyPageRow], current: CommitSeq) {
        pages = zip(Int64(0)..., rows).prefix { $0.0 == $0.1.page }.map { CachedHierarchyPage(row: $0.1) }
        rowCount = rows.count
        self.current = current
    }
}

/// One cached row as `open` judges it.
private struct CachedHierarchyPage {
    let number: Int64
    /// The decoded page; nil when the stored bytes no longer decode.
    let page: SpaceHierarchyPage?

    /// Decodes a stored row.
    init(row: HierarchyPageRow) {
        number = row.page
        page = (try? JSONDocument.parse(row.body)).flatMap { try? GetSpaceHierarchyResponse(json: $0.root) }.map { response in
            SpaceHierarchyPage(number: row.page, response: response, fetched: row.fetched)
        }
    }

    /// Whether the page can be served at `current`: unreadable and stale pages are refetched.
    func freshness(at current: CommitSeq, staleness: SpaceHierarchyStaleness) -> CachedFreshness {
        guard let page, !staleness.isStale(fetched: page.fetched, current: current) else {
            return .stale
        }
        return .fresh(page)
    }
}

/// Whether a cached page is served or refetched.
private enum CachedFreshness {
    /// Served as stored.
    case fresh(SpaceHierarchyPage)
    /// Refetched.
    case stale
}

/// Why a hierarchy read failed.
package enum SpaceHierarchyFailure: Error, Sendable, Equatable {
    /// The request failed; a refused `from` token is not a failure (pagination restarts instead).
    case network(NetworkFailure)
    /// The store could not be read or written.
    case store(StoreFailure)
}
