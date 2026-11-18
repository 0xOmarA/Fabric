import FabricCore
import FabricStore

@testable import FabricSearch
@testable import FabricSearchEngine

/// The reader with one store and one authority held, for tests that read the same plain file page after page; the
/// app hands the reader its snapshot on every read instead (`ReadTransaction` as both).
struct BoundReader<Store: SearchMatchStore, Authority: SearchAuthority> {
    /// The search file read.
    let store: Store
    /// The account store asked.
    let authority: Authority
    /// The reader.
    let reader: SearchFileReader

    /// A reader of `store` vouched for by `authority`.
    init(
        store: Store, authority: Authority, clock: any SearchReceiveClock, words: any SearchWordRanges,
        rankingLimit: Int = SearchFileReader.standardRankingLimit, cancelled: @escaping @Sendable () -> Bool = { false }
    ) {
        self.store = store
        self.authority = authority
        reader = SearchFileReader(clock: clock, words: words, rankingLimit: rankingLimit, cancelled: cancelled)
    }

    /// One page of `request`.
    func page(_ request: EngineRequest, use: UseFacts) throws(SearchReaderFailure) -> RankedPage {
        try reader.page(request, use: use, store: store, authority: authority)
    }

    /// The counts of `query`.
    func counts(_ query: EngineQuery) throws(SearchReaderFailure) -> SearchCounts {
        try reader.counts(query, store: store)
    }

    /// The total of `query` up to `cap`.
    func total(_ query: EngineQuery, upTo cap: Int) throws(SearchReaderFailure) -> SearchTotal {
        try reader.total(query, upTo: cap, store: store)
    }

    /// The corrections of `typed`.
    func corrections(of typed: UserText) throws(SearchReaderFailure) -> [SearchCorrection] {
        try reader.corrections(of: typed)
    }
}
