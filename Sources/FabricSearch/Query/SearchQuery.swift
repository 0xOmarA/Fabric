package import FabricCore
package import FabricStore

/// One search request; results apply only if `sequence` is still the newest for its view (SEARCH-05). Results
/// are always newest message first (DC 14.3 document key): `detail=none` keeps no term frequencies, so FTS5's
/// `bm25()` is 0.0 for every row (D23) and Fabric offers no relevance order.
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
    /// Hits in order, newest message first.
    package let hits: [SearchHit]
    /// For each room searched, what the local index covers.
    package let coverage: [RoomId: SearchCoverage]
    /// Whether more results exist.
    package let continuation: SearchContinuation
}

/// One verified result: an event reference that presentation renders with the normal row renderer, and the
/// effective text it matched in, from which highlight ranges are computed (DC 14.5 "Render", SEARCH-04).
package struct SearchHit: Sendable, Equatable {
    /// The event.
    package let event: EventId
    /// Its room.
    package let room: RoomId
    /// Its document key: message-time order.
    package let key: SearchDocKey
    /// The indexed effective plain text.
    package let text: UserText
}

/// Paging state of a search.
package enum SearchContinuation: Sendable, Equatable {
    /// Another page can be requested with this cursor.
    case more(SearchCursor)
    /// No further local results.
    case end
}

/// Where the next page starts: below the last candidate the previous page examined.
package struct SearchCursor: Sendable, Equatable {
    /// The smallest document key already examined; the next page reads only smaller keys.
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

    /// Coverage from its parts.
    package init(history: HistoryReach, waitingForKeys: Int, indexing: Int, unindexable: Int) {
        self.history = history
        self.waitingForKeys = waitingForKeys
        self.indexing = indexing
        self.unindexable = unindexable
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
}
