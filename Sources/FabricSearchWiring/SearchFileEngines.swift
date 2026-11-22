package import FabricCore
package import FabricSearch
internal import FabricSearchEngine
internal import FabricStore
internal import Synchronization

/// The search file's engine behind the seam (`docs/research/search-spec-proposal.md#the-search-engine-contract`, `docs/research/search-spec-proposal.md#the-search-engine-contract` section
/// 1): the one conformance to `SearchFileEngineMaking`, made by a process's launch when the switch chose the search
/// file, and the one module above the engine (backbone G10), so nothing else that composes the app, the agent or the
/// test host names an engine type.
///
/// Each account's engine reads the owner's search file (`AccountSearchParts.searchFile`, Search C's handle) in one
/// snapshot of the account store with the file attached: the move's rows and the store's coverage gaps for the gate,
/// then `with:`, the query, the use facts and the reader's page for a page.
///
/// ```swift
/// let engines = MessageSearchEngines(choice: options.searchEngine, searchFile: SearchFileEngines(now: { clock.nowMs() }))
/// ```
package struct SearchFileEngines: SearchFileEngineMaking {
    /// This Mac's clock in milliseconds since 1970: the use facts' windows and the first page's ranking clock.
    let now: @Sendable () -> Int64
    /// The analyser the queries are built with and the words are marked by.
    let analyzer: SearchAnalyzer

    /// Engines reading this Mac's clock through `now`.
    package init(now: @escaping @Sendable () -> Int64) {
        self.now = now
        analyzer = SearchAnalyzer(forms: SystemWordForms())
    }

    /// The search file's engine of the account of `parts`.
    package func account(_ parts: AccountSearchParts) -> any SearchFileSearch {
        WiredFileSearch(parts: parts, engines: self, vocabulary: WiredSpellingVocabulary())
    }

    /// The owner's side of the search file of the account of `user`: the writer's stage and its work.
    package func owner(account: AccountKey, user: UserId) -> (any SearchFileOwner)? {
        WiredFileOwner(user: user, engines: self)
    }
}

/// One account's search file engine.
struct WiredFileSearch: SearchFileSearch {
    /// The account's parts.
    let parts: AccountSearchParts
    /// The process's engines.
    let engines: SearchFileEngines
    /// The account's sealed word list, kept only in memory.
    let vocabulary: WiredSpellingVocabulary

    /// Whether the owner's file holds every conversation of `scope` that `visible` lets the asker see: none while this
    /// process holds no file, nothing before the move began, and never a conversation with a coverage gap.
    func covers(_ scope: SearchScope, visible: SearchVisibility) async -> Bool {
        guard let handle = await parts.searchFile() else {
            return false
        }
        let file = handle.file
        let rooms = WiredScope.rooms(of: scope, visible: visible)
        do {
            return try await file.readers.read { snapshot throws(StoreFailure) in
                let state = try WiredMoveState.read(salt: file.identity.salt, in: snapshot)
                let gaps = try SearchCoverageReading.gaps(among: rooms, in: snapshot)
                return SearchMoveCoverage.covers(scope, visible: visible, state: state, gaps: gaps)
            }.value
        } catch {
            return false
        }
    }

    /// Whether this process holds the owner's file and its move has begun: from then on a page of the file carries the
    /// file's coverage, which says what it does not hold yet.
    var answers: Bool {
        get async {
            guard let handle = await parts.searchFile() else {
                return false
            }
            let file = handle.file
            do {
                return try await file.readers.read { snapshot throws(StoreFailure) in
                    try WiredMoveState.read(salt: file.identity.salt, in: snapshot).begun
                }.value
            } catch {
                return false
            }
        }
    }

    /// One view's pages of the file.
    func pager() -> any MessageSearchPaging {
        WiredFilePager(parts: parts, engines: engines)
    }

    /// Corrections from the current sealed index. A conversation-limited grant cannot use an account-wide word list.
    func corrections(of typed: UserText, visible: SearchVisibility) async throws(SearchFailure) -> [SearchSuggestedWord] {
        guard case .everything = visible, SpellingLexicon.accepts(typed),
            let handle = await parts.searchFile()
        else {
            return []
        }
        let file = handle.file
        let now = engines.now()
        let vocabulary = vocabulary
        do throws(StoreFailure) {
            let lexicon = try await file.readers.read { snapshot throws(StoreFailure) in
                try vocabulary.read(file: file.identity, now: now, in: snapshot)
            }.value
            var work = CorrectionWork()
            return lexicon.corrections(of: typed, work: &work).map {
                SearchSuggestedWord(word: $0.word, messages: $0.messages, distance: $0.distance)
            }
        } catch {
            if case .io(let code) = error, code == SearchMoveRun.damagedPageCode {
                await WiredDamage.replace(handle, seen: file.identity)
                throw .indexDamaged
            }
            throw .store(error)
        }
    }
}

/// The account's spelling vocabulary, rebuilt at most once a minute while the same file's applied commit changes.
final class WiredSpellingVocabulary: Sendable {
    /// One read of a file's written words.
    private struct Entry: Sendable {
        /// The file those words belong to.
        let file: SearchFileIdentity
        /// Its highest applied commit at the read.
        let commit: Int64?
        /// When the vocabulary was read in milliseconds.
        let built: Int64
        /// The bounded vocabulary.
        let lexicon: SpellingLexicon
    }

    /// The last vocabulary and the lock preventing duplicate rebuilds.
    private let cached = Mutex<Entry?>(nil)

    /// Reuses or rebuilds the vocabulary off the main thread in the reader's snapshot.
    func read(file: SearchFileIdentity, now: Int64, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SpellingLexicon {
        let commit = try SearchFileWords.appliedCommit(in: snapshot)
        return try cached.withLock { (entry: inout Entry?) throws(StoreFailure) in
            if let entry, entry.file == file, entry.commit == commit || (now >= entry.built && now - entry.built < 60_000) {
                return entry.lexicon
            }
            let words = try SearchFileWords.read(
                minLength: SpellingLexicon.shortestCandidate, maxLength: SpellingLexicon.longestWord, limit: SpellingLexicon.capacity, in: snapshot)
            let lexicon = SpellingLexicon(words.map { LexiconTerm(stored: $0.word, messages: $0.messages) })
            entry = Entry(file: file, commit: commit, built: now, lexicon: lexicon)
            return lexicon
        }
    }
}

/// The conversations a scope and a visibility leave, nil for every conversation of the account.
enum WiredScope {
    /// The rooms of `scope` that `visible` lets the asker see; nil for the whole account seen whole.
    static func rooms(of scope: SearchScope, visible: SearchVisibility) -> [RoomId]? {
        switch (scope, visible) {
        case (.account, .everything): nil
        case (.account, .only(let seen)): seen.sorted { $0.rawValue < $1.rawValue }
        case (.rooms(let scoped), .everything): scoped.rooms.sorted { $0.rawValue < $1.rawValue }
        case (.rooms(let scoped), .only(let seen)): scoped.rooms.intersection(seen).sorted { $0.rawValue < $1.rawValue }
        }
    }

    /// The reader's form of a visibility: nil for everything, else the set of conversations it may show.
    static func visibleSet(_ visible: SearchVisibility) -> Set<RoomId>? {
        switch visible {
        case .everything: nil
        case .only(let seen): seen
        }
    }
}

/// The move's state of the file attached to a snapshot: its rows, and whether the store's mirror names its salt.
enum WiredMoveState {
    /// The state of the file whose salt is `salt`.
    static func read(salt: SearchFileSalt, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SearchMoveState {
        var rows: [RoomId: SearchMoveProgress] = [:]
        for row in try snapshot.query(WiredMoveRowsQuery.all, NoBindings()) {
            rows[row.room] = row.progress
        }
        let moved = try SearchMoveMirror.moved(in: snapshot) == salt
        return SearchMoveState(salt: salt.bytes, conversations: rows, moved: moved)
    }
}
