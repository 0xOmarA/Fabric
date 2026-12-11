package import FabricCore
package import FabricStore

/// One search request; results apply only if `sequence` is still the newest for its view (SEARCH-05). Results come
/// in two groups (DC 14.5 "Order"): the messages in which every term is a whole word, then those in which a term only
/// begins a word, each newest message first (DC 14.3 document key). `detail=none` keeps no term frequencies, so FTS5's
/// `bm25()` is 0.0 for every row (D23) and Fabric has no finer relevance order.
package struct SearchQuery: Sendable, Equatable {
    /// The user's text, never interpreted as FTS syntax.
    package let text: UserText
    /// Rooms in scope.
    package let scope: SearchScope
    /// Monotonic per view.
    package let sequence: UInt64

    /// A query.
    package init(text: UserText, scope: SearchScope, sequence: UInt64) {
        self.text = text
        self.scope = scope
        self.sequence = sequence
    }
}

/// Which rooms a query searches.
package enum SearchScope: Sendable, Equatable {
    /// Every room of the account.
    case account
    /// These rooms (one room, a space's rooms, the DMs), each becoming a room token in the match (DC 14.5).
    case rooms(SearchRooms)
}

/// A non-empty set of rooms, so a scope can never search "no rooms" by accident.
package struct SearchRooms: Sendable, Equatable {
    /// The rooms.
    package let rooms: Set<RoomId>

    /// A set of at least one room.
    package init(_ rooms: Set<RoomId>) throws(SearchScopeError) {
        guard !rooms.isEmpty else {
            throw .noRooms
        }
        self.rooms = rooms
    }

    /// One room.
    package init(single room: RoomId) {
        rooms = [room]
    }
}

/// Why a scope cannot be built.
package enum SearchScopeError: Error, Sendable, Equatable {
    /// A room scope needs at least one room.
    case noRooms
}

/// A page of results with per-room coverage.
package struct SearchPage: Sendable {
    /// Hits in order: whole-word hits newest first, then word-beginning hits newest first.
    package let hits: [SearchHit]
    /// For each room searched, what the local index covers.
    package let coverage: [RoomId: SearchCoverage]
    /// The rooms of the scope a server search would cover (`ServerSearchRooms.eligible`, read on the page's snapshot):
    /// unencrypted rooms whose stored history does not reach the start. "Search older messages on the server" is
    /// offered only when this holds a room (DC 14.9), from the same predicate as the `/search` filter, so the offer
    /// and the filter cannot drift apart (CR-W6-15).
    package let serverRooms: [RoomId]
    /// Whether more results exist.
    package let continuation: SearchContinuation
    /// The work the page took on its snapshot. Nothing decides on it; tests compare it across index sizes, because the
    /// first-page budget of DC 17 is checked by counted work rather than by a clock (docs/TESTING.md rule 4).
    package let work: SearchPageWork
}

/// The counted work of one local search page (DC 14.5, 17): how many FTS5 candidate statements it ran, how many
/// candidates it read and verified, and the SQLite virtual-machine steps of every statement on its snapshot.
///
/// Every field is deterministic for a given store, so a test asserts that the first page of a query costs the same
/// work over 10,000 and 100,000 documents: a plan that sorts or scans the term's postings, or a scope applied after
/// the MATCH instead of inside it, examines more candidates or runs more steps as the index grows.
package struct SearchPageWork: Sendable, Hashable {
    /// `CandidateQuery` batches the page ran.
    package let candidateBatches: Int
    /// Candidates the page read from FTS5 and verified, hits and rejects together.
    package let candidatesExamined: Int
    /// The virtual-machine steps of every statement of the page's snapshot (`ReadTransaction.statementSteps`).
    package let statementSteps: Int64
}

/// One result: an event reference that presentation renders with the normal row renderer, the effective text it
/// matched in, and what to emphasise in it (DC 14.5 "Render", 14.9; SEARCH-04).
///
/// A local hit is a verified message whose terms are emphasised. A server hit (`ServerSearchHitReader`) is any result
/// the server returned that this store holds and lists: a message the local post-filter may not match (a stemmed
/// match), or a room name or topic change, emphasising the server's `highlights` (CR-W6-14).
package struct SearchHit: Sendable, Equatable {
    /// The event.
    package let event: EventId
    /// Its room.
    package let room: RoomId
    /// Its document key, message-time order; a result without a document (a name or topic change) takes the last key
    /// of its clamped millisecond, as a merged result always has.
    package let key: SearchDocKey
    /// The effective plain text: a message's indexed text, the new name, or the new topic.
    package let text: UserText
    /// What the event is, so the surface renders a message as a message and a change as an event line.
    package let kind: SearchHitKind
    /// What the surface emphasises in `text`.
    package let emphasis: SearchEmphasis

    /// A hit of these facts.
    package init(event: EventId, room: RoomId, key: SearchDocKey, text: UserText, kind: SearchHitKind, emphasis: SearchEmphasis) {
        self.event = event
        self.room = room
        self.key = key
        self.text = text
        self.kind = kind
        self.emphasis = emphasis
    }
}

/// What a search result's event is (DC 14.9; `search.md`: the server searches `content.body` of `m.room.message`,
/// `content.name` of `m.room.name` and the topic of `m.room.topic`).
package enum SearchHitKind: Sendable, Equatable {
    /// A message, sticker or poll, the only kind the local index finds.
    case message
    /// An `m.room.name` change; the text is the new name.
    case roomNameChange
    /// An `m.room.topic` change; the text is the new topic's plain text.
    case roomTopicChange
}

/// What a result emphasises in its text (SEARCH-04).
package enum SearchEmphasis: Sendable, Equatable {
    /// The query's own terms (a local hit).
    case queryTerms
    /// The words the server listed in the page's `highlights` (a server hit): a stemmed match shows the word that
    /// matched, not the typed term. User text, never logged.
    case serverHighlights([UserText])
}

/// Paging state of a search.
package enum SearchContinuation: Sendable, Equatable {
    /// Another page can be requested with this cursor.
    case more(SearchCursor)
    /// No further local results.
    case end
}

/// Where the next page starts: in the result group the previous page ended in, below the last candidate it examined
/// there (DC 14.5 "Order"); a group the previous page finished is never read again.
package struct SearchCursor: Sendable, Equatable {
    /// The group the next page reads first.
    let group: ResultGroup
    /// The smallest document key of `group` already examined; the next page reads only smaller keys of that group.
    let below: SearchDocKey
}

/// Coverage of one room (backbone 5.5 "Search coverage"); all parts can hold at once.
package struct SearchCoverage: Sendable, Equatable {
    /// How far stored history reaches.
    package let history: HistoryReach
    /// Stored events still undecryptable, so not searchable yet.
    package let waitingForKeys: Int
    /// Stored events queued for indexing.
    package let indexing: Int
    /// Stored events that cannot be indexed (malformed, no text).
    package let unindexable: Int
    /// Messages eviction took before the search file held them (`search_kept` rows `notInFile`): history search
    /// cannot reach until a page brings them back, so the conversation's coverage never claims completeness while any
    /// remain.
    package let unreachable: Int

    /// Coverage from its parts.
    package init(history: HistoryReach, waitingForKeys: Int, indexing: Int, unindexable: Int, unreachable: Int = 0) {
        self.history = history
        self.waitingForKeys = waitingForKeys
        self.indexing = indexing
        self.unindexable = unindexable
        self.unreachable = unreachable
    }

    /// Whether search may say the conversation's history is all searchable: it reaches the room's start or the
    /// visibility limit, nothing waits for keys or indexing, and eviction took no message the search file did not hold.
    package var isComplete: Bool {
        history != .gapsRemain && waitingForKeys == 0 && indexing == 0 && unreachable == 0
    }

    /// Adds coverage limits read directly from the store, including those already present on upgrade.
    func with(unreachable: Int, hasHistoryGap: Bool) -> SearchCoverage {
        SearchCoverage(history: hasHistoryGap ? .gapsRemain : history, waitingForKeys: waitingForKeys, indexing: indexing,
                       unindexable: unindexable, unreachable: unreachable)
    }

    /// The coverage of a room the index has never touched: nothing stored is known to be searchable, and its
    /// history is not known to reach the start.
    static let untouched = SearchCoverage(history: .gapsRemain, waitingForKeys: 0, indexing: 0, unindexable: 0)
}

/// What a query run produced (SEARCH-05).
package enum SearchOutcome: Sendable {
    /// The page for the newest query of its view.
    case page(SearchPage)
    /// A newer query of the same view started; this one stopped and its results must not be shown.
    case superseded
}

/// Why a query failed; shown inline once per query (SEARCH-10), never with URLs or tokens.
package enum SearchFailure: Error, Sendable {
    /// FTS5 reported damage (`SQLITE_CORRUPT_VTAB`, D15); the damage sink was told so the rebuild runs.
    case indexDamaged
    /// The store's sealing key is not readable now (C29), so text cannot be verified.
    case keyUnavailable(Unavailability)
    /// Another store failure.
    case store(StoreFailure)
    /// The cursor names a search file that is gone or another engine than the one asked: the list starts again from
    /// its first page.
    case cursorExpired
    /// The answering engine cannot run this clause; the consumer shows what it cannot use (Q6).
    case unsupported(SearchUnsupported)
}

/// The search coverage of rooms, for the coverage note and its tests (backbone 5.5 "Search coverage").
package enum SearchCoverageReading {
    /// The coverage of each of `rooms`, as a page reports it.
    package static func coverage(of rooms: SearchRooms, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RoomId: SearchCoverage] {
        try SearchRepository.coverage(of: .rooms(rooms), in: snapshot)
    }

    /// The coverage report of `scope` as `visible` lets the asker see it, from the store's own facts per conversation
    /// (how far its history reaches, messages waiting for keys, messages never searchable), with the search file's
    /// `preparing` figure when the file answers while it is still built: what any engine answering from this store can
    /// truthfully say (`docs/research/search-spec-proposal.md#the-search-engine-contract`).
    package static func report(
        of scope: SearchScope, visible: SearchVisibility, preparing: SearchPreparing?, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> SearchCoverageReport {
        var coverage = try SearchRepository.coverage(of: scope, in: snapshot)
        if case .only(let seen) = visible {
            coverage = coverage.filter { seen.contains($0.key) }
        }
        let report = BlindIndexPager.report(coverage)
        // How far back each conversation with history still to download is searched (C4, C6): the note says "Searched back
        // to … Older messages are still downloading" from it, so a search while the history sync runs never reads as
        // having searched everything (C-399).
        let short = report.incomplete.filter { $0.history == .gapsRemain }.map(\.room)
        let reach = try SearchedHistoryReading.of(short, in: snapshot)
        let incomplete = report.incomplete.map { conversation in
            SearchConversationCoverage(
                room: conversation.room, history: conversation.history, searchedBack: reach[conversation.room] ?? conversation.searchedBack,
                waitingForKeys: conversation.waitingForKeys, queued: conversation.queued, unreadable: conversation.unreadable, cut: conversation.cut)
        }
        return SearchCoverageReport(searched: report.searched, incomplete: incomplete, preparing: preparing)
    }

    /// The conversations among `rooms` (every conversation when nil) with a coverage gap: a message eviction took
    /// before its text reached the search file (`search_kept` `notInFile`). The gate never counts such a conversation
    /// as covered by the file (search-spec-proposal.md#the-search-engine-contract). One seek per room, or one statement for every conversation.
    package static func gaps(among rooms: [RoomId]?, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Set<RoomId> {
        var gaps: Set<RoomId> = []
        guard let rooms else {
            for room in try SearchKeptRows.gapRooms(in: snapshot) {
                if case .interned(let id) = try snapshot.identifier(of: room) {
                    gaps.insert(id)
                }
            }
            return gaps
        }
        for room in rooms {
            if case .interned(let nid) = try snapshot.lookup(room), try SearchKeptRows.hasGap(nid, in: snapshot) {
                gaps.insert(room)
            }
        }
        return gaps
    }
}
