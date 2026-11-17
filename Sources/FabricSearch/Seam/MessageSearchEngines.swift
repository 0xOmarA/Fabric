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
    private let searchFile: (any SearchFileEngineMaking)?

    /// The engines of a process whose switch reads `choice`, with the search file's engine from `searchFile`.
    package init(choice: SearchEngineChoice, searchFile: (any SearchFileEngineMaking)? = nil) {
        self.choice = choice
        self.searchFile = searchFile
    }

    /// The message search of one account.
    package func account(_ parts: AccountSearchParts) -> any AccountMessageSearch {
        switch (choice, searchFile) {
        case (.searchFile, let maker?):
            return maker.account(parts)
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

    /// Parts from their values.
    package init(account: AccountKey, user: UserId, readers: ReaderPool, damage: any SearchDamageSink) {
        self.account = account
        self.user = user
        self.readers = readers
        self.damage = damage
    }
}

/// Builds the search file's engine of an account: the wiring module's one conformance, above the engine module, so
/// nothing at or below FabricRuntime depends on the engine (backbone G10).
package protocol SearchFileEngineMaking: Sendable {
    /// The message search of the account of `parts`.
    func account(_ parts: AccountSearchParts) -> any AccountMessageSearch
}

/// The message search of one account.
package protocol AccountMessageSearch: Sendable {
    /// The engine answering now.
    var answering: SearchEngineChoice { get async }
    /// The searches of one view: its own sequence, so a newer query of that view supersedes an older one (P4,
    /// DC 14.5).
    func view() -> any MessageSearching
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

    /// A new session, with a sequence of its own.
    func view() -> any MessageSearching {
        SearchSession(readers: parts.readers, damage: parts.damage)
    }
}
