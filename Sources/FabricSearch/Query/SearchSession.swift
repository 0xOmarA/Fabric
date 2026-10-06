internal import FabricCore
package import FabricStore
internal import Synchronization

/// The local message search of one view (DC 14.5, SEARCH-05): queries carry a sequence number monotonic per
/// view, and only the newest query's results apply.
///
/// Each query runs on a reader, off the writer and off the main actor, and stops between candidate batches as
/// soon as a newer sequence starts or its task is cancelled, answering `.superseded`; a query whose sequence is
/// already older than the newest one started never runs. FTS5 damage (`SQLITE_CORRUPT_VTAB`, D15) is reported to
/// the damage sink, which requests the rebuild, and surfaces as `SearchFailure.indexDamaged`, shown once inline.
///
/// ```swift
/// let session = SearchSession(readers: readers, damage: sink)
/// switch try await session.firstPage(SearchQuery(text: text, scope: .account, sequence: 7)) {
/// case .page(let page): show(page)
/// case .superseded: break
/// }
/// ```
package final class SearchSession: Sendable {
    /// Verified hits per page (DC 14.5).
    package static let pageSize = 30

    /// The readers queries run on.
    private let readers: ReaderPool
    /// Where FTS5 damage is reported.
    private let damage: any SearchDamageSink
    /// The newest sequence started in this view.
    private let newest = Mutex<UInt64?>(nil)

    /// A session over `readers` reporting damage to `damage`.
    package init(readers: ReaderPool, damage: any SearchDamageSink) {
        self.readers = readers
        self.damage = damage
    }

    /// The first page of `query`.
    package func firstPage(_ query: SearchQuery) async throws(SearchFailure) -> SearchOutcome {
        try await run(query, below: nil)
    }

    /// The page of `query` after `cursor` (the same query's previous page).
    package func nextPage(_ query: SearchQuery, after cursor: SearchCursor) async throws(SearchFailure) -> SearchOutcome {
        try await run(query, below: cursor)
    }

    /// Runs one page unless a newer sequence started.
    private func run(_ query: SearchQuery, below cursor: SearchCursor?) async throws(SearchFailure) -> SearchOutcome {
        guard begin(query.sequence) else {
            return .superseded
        }
        let interval = Signposts.begin(.searchQuery)
        defer { interval.end() }
        let stop = StopFlag()
        let sequence = query.sequence
        let repository = SearchRepository(pageSize: Self.pageSize)
        let outcome: Result<SearchPage?, StoreFailure> = await withTaskCancellationHandler {
            do throws(StoreFailure) {
                let page = try await readers.read { snapshot throws(StoreFailure) in
                    try repository.page(
                        query, below: cursor, shouldStop: { stop.isRaised || !self.isNewest(sequence) }, in: snapshot)
                }
                return .success(page.value)
            } catch {
                return .failure(error)
            }
        } onCancel: {
            stop.raise()
        }
        switch outcome {
        case .success(let page?) where isNewest(sequence):
            return .page(page)
        case .success:
            return .superseded
        case .failure(.corruptProjection(let projection)) where projection == SearchIndex.name:
            await damage.damaged(.messageIndex)
            throw .indexDamaged
        case .failure(.sealingKeyUnavailable(let reason)):
            throw .keyUnavailable(reason)
        case .failure(let failure):
            throw .store(failure)
        }
    }

    /// Records `sequence` as the newest unless a newer one started; false when it is already older.
    private func begin(_ sequence: UInt64) -> Bool {
        newest.withLock { newest in
            if let current = newest, current > sequence {
                return false
            }
            newest = sequence
            return true
        }
    }

    /// Whether `sequence` is still the newest.
    private func isNewest(_ sequence: UInt64) -> Bool {
        newest.withLock { $0 == sequence }
    }
}

/// Receives FTS5 damage a query met; the account runtime implements it by writing
/// `SearchVerificationJob.requestRebuild(of: target)` in a job transaction, so the rebuild runs on the next drain
/// (DC 14.8: any search statement failing with `SQLITE_CORRUPT_VTAB` triggers the rebuild).
///
/// Damage only a query sees (a corrupt leaf page that no write reads) would otherwise never be repaired, so both
/// the message search (`SearchSession`, `.messageIndex`) and the room and people search (`DirectorySearch`,
/// `.directories`) report here, each naming the table family it read, so neither family's damage rebuilds the
/// other.
package protocol SearchDamageSink: Sendable {
    /// A statement on `target`'s FTS5 tables reported `SQLITE_CORRUPT_VTAB`.
    func damaged(_ target: SearchRebuildTarget) async
}

/// A flag a cancellation handler raises and a reader-side loop polls.
private final class StopFlag: Sendable {
    /// Whether the query should stop.
    private let raised = Mutex(false)

    /// A lowered flag.
    init() {}

    /// Raises the flag.
    func raise() {
        raised.withLock { $0 = true }
    }

    /// Whether the flag is raised.
    var isRaised: Bool {
        raised.withLock { $0 }
    }
}
