internal import FabricCore
package import FabricE2EE
package import FabricStore
internal import Synchronization

/// The local message search of one view (DC 14.5, SEARCH-05): queries carry a sequence number monotonic per
/// view, and only the newest query's results apply.
///
/// Each query runs on a reader, off the writer and off the main actor, and stops between candidate batches as
/// soon as a newer sequence starts or its task is cancelled, answering `.superseded`; a query whose sequence is
/// already older than the newest one started never runs.
package final class SearchSession: Sendable {
    /// Verified hits per page (DC 14.5).
    package static let pageSize = 30

    /// The readers queries run on.
    private let readers: ReaderPool
    private let classifier: SearchClassifier
    private let file: @Sendable () async -> SearchFileHandle?
    /// The newest sequence started in this view.
    private let newest = Mutex<UInt64?>(nil)

    package init(readers: ReaderPool, plaintext: any EventPlaintextSource, file: @escaping @Sendable () async -> SearchFileHandle? = { nil }) {
        self.file = file
        self.readers = readers
        classifier = SearchClassifier(plaintext: plaintext)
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
        let ranges = await file()?.recovery.withLock { $0 }
        let repository = SearchRepository(pageSize: Self.pageSize, classifier: classifier, ranges: ranges)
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

/// Reports a damaged directory to the account owner for repair.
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

    func raise() {
        raised.withLock { $0 = true }
    }

    var isRaised: Bool {
        raised.withLock { $0 }
    }
}
