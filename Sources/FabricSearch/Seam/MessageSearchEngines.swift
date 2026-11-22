package import FabricCore
package import FabricStore

/// The one way to message search (`docs/research/search-spec-proposal.md#the-search-engine-contract`): FabricRuntime, the window and the tool
/// for programs ask an account's `AccountMessageSearch` and never build an engine themselves; a tooling test
/// (`SearchSeamGuardTests`) fails when a source outside the engines constructs one.
///
/// One value per process, made at launch from the switch (`SearchEngineChoice`) and kept in `RuntimeEnvironment.search`.
/// The search file's engine comes from the wiring module above the engine, as `searchFile`; until it is linked, a
/// choice of the search file answers with today's engine and says so (`AccountMessageSearch.answering`).
///
/// ```swift
/// let engines = MessageSearchEngines(choice: options.searchEngine)
/// let search = engines.account(AccountSearchParts(account: key, user: me, readers: readers, damage: sink))
/// let outcome = try await search.view().firstPage(SearchQuery(text: UserText("pricing"), scope: .account, sequence: 1))
/// ```
package struct MessageSearchEngines: Sendable {
    /// The engine the switch asked for.
    package let choice: SearchEngineChoice
    /// The search file's engine, when the process links it.
    let searchFileEngine: (any SearchFileEngineMaking)?

    /// The engines of a process whose switch reads `choice`, with the search file's engine from `searchFile`.
    package init(choice: SearchEngineChoice, searchFile: (any SearchFileEngineMaking)? = nil) {
        self.choice = choice
        searchFileEngine = searchFile
    }

    /// The message search of one account: today's engine alone, or, with the search file chosen and linked, the gate
    /// that answers each query with the search file once its scope is moved and with today's engine until then.
    package func account(_ parts: AccountSearchParts) -> any AccountMessageSearch {
        switch (choice, searchFileEngine) {
        case (.searchFile, let maker?):
            return GatedMessageSearch(today: BlindIndexMessageSearch(parts: parts), file: maker.account(parts))
        case (.searchFile, nil), (.blindIndex, _):
            return BlindIndexMessageSearch(parts: parts)
        }
    }
}

/// What an engine is built from for one account. It holds no request sender: no engine behind the seam can reach a
/// server (search spec C3; `OtherServerReachTests`); server search (DC 14.9) is the lease's own path.
package struct AccountSearchParts: Sendable {
    /// The account.
    package let account: AccountKey
    /// Its user.
    package let user: UserId
    /// The account store's readers.
    package let readers: ReaderPool
    /// Where damage a query meets is reported, so the index is rebuilt (DC 14.8).
    package let damage: any SearchDamageSink
    /// The account's search file as its owner holds it (`SearchFileHandle`: its readers, which read the store and the
    /// file in one snapshot, and its replacement), asked at each query: nil in a process that does not own the
    /// account, before acquisition, or when the switch did not choose the search file.
    package let searchFile: @Sendable () async -> SearchFileHandle?

    /// Parts from their values; `searchFile` is the owner's lookup (`AccountRuntime.searchFile`), none by default.
    package init(
        account: AccountKey, user: UserId, readers: ReaderPool, damage: any SearchDamageSink,
        searchFile: @escaping @Sendable () async -> SearchFileHandle? = { nil }
    ) {
        self.account = account
        self.user = user
        self.readers = readers
        self.damage = damage
        self.searchFile = searchFile
    }
}

/// Builds the search file's engine of an account: the wiring module's one conformance, above the engine module, so
/// nothing at or below FabricRuntime depends on the engine (backbone G10).
package protocol SearchFileEngineMaking: Sendable {
    /// The search file's engine of the account of `parts`.
    func account(_ parts: AccountSearchParts) -> any SearchFileSearch
    /// The owner's side of the search file of the account of `user` (`SearchFileOwner`), made when its store is
    /// composed; nil from an engine that writes no file.
    func owner(account: AccountKey, user: UserId) -> (any SearchFileOwner)?
}

extension SearchFileSearch {
    /// An engine that does not say answers only where it covers.
    package var answers: Bool {
        get async { false }
    }
}

extension SearchFileEngineMaking {
    /// An engine that writes no file (a test's stand-in of the reading side) has no owner's side.
    package func owner(account: AccountKey, user: UserId) -> (any SearchFileOwner)? {
        nil
    }
}

/// The search file's engine of one account, as the gate asks it (`docs/research/search-spec-proposal.md#the-search-engine-contract`).
package protocol SearchFileSearch: Sendable {
    /// Whether the file holds everything the store holds of every conversation of `scope` the asker may see: each is
    /// moved for the file's salt, or first seen after the move started.
    func covers(_ scope: SearchScope, visible: SearchVisibility) async -> Bool
    /// Whether the file can answer a query at all now, covering its scope or not: it exists and its move has begun, so
    /// each answer carries the file's own coverage of what it lacks.
    var answers: Bool { get async }
    /// The pages of one view, every answer the search file's.
    func pager() -> any MessageSearchPaging
    /// The index's words close to `typed` (T1, T2), best first, among what `visible` lets the asker see.
    func corrections(of typed: UserText, visible: SearchVisibility) async throws(SearchFailure) -> [SearchSuggestedWord]
}

/// The message search of one account.
package protocol AccountMessageSearch: Sendable {
    /// The engine answering account-wide now.
    var answering: SearchEngineChoice { get async }
    /// The engine a first page of `scope`, seen by an asker who may see `visible`, would be answered by now.
    func answering(_ scope: SearchScope, visible: SearchVisibility) async -> SearchEngineChoice
    /// The searches of one view of today's window: its own sequence, so a newer query of that view supersedes an older
    /// one (P4, DC 14.5). Today's engine answers them, whatever the switch says, until the window reads `pager()`.
    func view() -> any MessageSearching
    /// The pages of one view: its own sequence; every page of a query from the engine that answered its first page.
    func pager() -> any MessageSearchPaging
    /// What the engine answering `scope` for `visible` honours, so the window and the tool offer nothing else.
    func abilities(_ scope: SearchScope, visible: SearchVisibility) async -> SearchAbilities
    /// The index's words close to `typed` (T1, T2), best first; none from an engine without corrections. When to offer
    /// one ("Showing results for", "Did you mean", never for a phrase or a filter: T4, T5, T8) is `SpellingHelp`'s.
    func corrections(of typed: UserText, visible: SearchVisibility) async throws(SearchFailure) -> [SearchSuggestedWord]
}

/// One view's pages through the seam (step A2).
package protocol MessageSearchPaging: Sendable {
    /// One page of `request`: the first when it has no cursor, else the page after it from the cursor's engine.
    func page(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageOutcome
    /// The counts of `request`'s matches (S16, P3) from the engine that would answer its first page; nil from an
    /// engine that cannot count.
    func counts(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageCounts?
}

/// The searches of one view (DC 14.5, SEARCH-05): the first page of a query and the page after a cursor.
package protocol MessageSearching: Sendable {
    /// The first page of `query`.
    func firstPage(_ query: SearchQuery) async throws(SearchFailure) -> SearchOutcome
    /// The page of `query` after `cursor`.
    func nextPage(_ query: SearchQuery, after cursor: SearchCursor) async throws(SearchFailure) -> SearchOutcome
}

/// Today's session is one view's searches of today's engine.
extension SearchSession: MessageSearching {}

/// Today's engine behind the seam: each view a `SearchSession` over the account's readers.
struct BlindIndexMessageSearch: AccountMessageSearch {
    /// The account's parts.
    let parts: AccountSearchParts

    /// Today's engine answers.
    var answering: SearchEngineChoice { .blindIndex }

    /// Today's engine answers every scope.
    func answering(_ scope: SearchScope, visible: SearchVisibility) async -> SearchEngineChoice { .blindIndex }

    /// A new session, with a sequence of its own.
    func view() -> any MessageSearching {
        SearchSession(readers: parts.readers, damage: parts.damage)
    }

    /// A new session's pages.
    func pager() -> any MessageSearchPaging {
        BlindIndexPager(session: SearchSession(readers: parts.readers, damage: parts.damage))
    }

    /// Today's engine honours quoted phrases and newest first, no filter, no count and no correction.
    func abilities(_ scope: SearchScope, visible: SearchVisibility) async -> SearchAbilities { .todaysIndex }

    /// Today's engine has no word list.
    func corrections(of typed: UserText, visible: SearchVisibility) async throws(SearchFailure) -> [SearchSuggestedWord] { [] }
}
