package import FabricCore
package import FabricStore

/// "Search older messages on the server" (DC 14.9, SEARCH-08): for unencrypted rooms whose stored history does
/// not reach the room start, `POST /search` with `room_events`, `order_by: recent` (the local order),
/// `event_context` of 3 events before and after, and a filter restricted to those rooms.
///
/// FabricSearch sits below FabricAPI (backbone 1.1), so the request goes through `ServerSearchSource`, which the
/// account runtime implements over the generated `search` endpoint (`AccountServerSearch`); the same adapter merges
/// the results and their context as islands (`Arrival.serverSearch`, DC 7.5, FabricSync's `ServerSearchIslands`) in
/// a transaction, where `SearchIndex` indexes them inline, so the next local query finds them and opening a result
/// needs no further request.
package struct ServerSearchRequest: Sendable, Equatable {
    /// Events of context requested before each result.
    package static let contextBefore = 3
    /// Events of context requested after each result.
    package static let contextAfter = 3
    /// The maximum number of results requested in one page (the filter's `limit`). The account runtime stores
    /// them `resultsPerCommit` at a time, so every event a page stores is still indexed by the commit that stores it.
    package static let resultLimit = 20
    /// The results stored in one commit: as many as fit, each with its full context, in one transaction's inline
    /// indexing budget (64 / 7 = 9 results).
    package static let resultsPerCommit = InlineIndexBudget.eventLimit / (1 + contextBefore + contextAfter)

    /// The user's text, sent as `search_term`.
    package let term: UserText
    /// The rooms of the filter: unencrypted, history not reaching the start.
    package let rooms: [RoomId]
    /// The `next_batch` of the previous page, absent for the first page.
    package let batch: ServerSearchBatch?

    /// A request for one page.
    package init(term: UserText, rooms: [RoomId], batch: ServerSearchBatch?) {
        self.term = term
        self.rooms = rooms
        self.batch = batch
    }
}

/// A `next_batch` token of `POST /search`; never logged or shown (SEARCH-10).
package struct ServerSearchBatch: Sendable, Hashable {
    /// The token text.
    package let token: String

    /// Wraps a received token.
    package init(token: String) {
        self.token = token
    }
}

/// One result of a server search page.
package struct ServerSearchResult: Sendable, Equatable {
    /// The event.
    package let event: EventId
    /// Its room.
    package let room: RoomId
    /// Its `origin_server_ts`, for the merged order only (clamped like a document key).
    package let originServerTimestamp: Int64

    /// A result.
    package init(event: EventId, room: RoomId, originServerTimestamp: Int64) {
        self.event = event
        self.room = room
        self.originServerTimestamp = originServerTimestamp
    }
}

/// One page of server results.
package struct ServerSearchPage: Sendable, Equatable {
    /// The results, newest first.
    package let results: [ServerSearchResult]
    /// The page's `highlights` (`search.yaml`: "words which should be highlighted, useful for stemming which may
    /// change the query terms"), shown emphasised in the results' text; user text, never logged.
    package let highlights: [UserText]
    /// The homeserver-clock instant the page arrived by (its `Date`, or no limit when it had none): a result the
    /// index holds no document for is ordered by its `origin_server_ts` clamped to it, as a document key is (DC 14.3).
    package let receiveLimit: ServerInstant
    /// Whether the server offers another page.
    package let continuation: ServerSearchContinuation

    /// A page.
    package init(
        results: [ServerSearchResult], highlights: [UserText], receiveLimit: ServerInstant, continuation: ServerSearchContinuation
    ) {
        self.results = results
        self.highlights = highlights
        self.receiveLimit = receiveLimit
        self.continuation = continuation
    }
}

/// Whether a server search has more pages (a server need not support pagination, `search.md`).
package enum ServerSearchContinuation: Sendable, Equatable {
    /// Another page with this token.
    case more(ServerSearchBatch)
    /// No more results.
    case end
}

/// Why a server search page failed; shown inline once per query, never with a URL or token (SEARCH-10).
package enum ServerSearchFailure: Error, Sendable, Equatable {
    /// The server does not search: FabricNet classified the answer as `NetworkFailure.rejected(.unrecognized, status:)`
    /// (`M_UNRECOGNIZED`, a 404 or 405 with no Matrix error body, or a 501), so the surface can say the server does not
    /// search instead of offering a retry that cannot work (DESIGN 4.4, W14.4; CR-W6-15).
    case unrecognized
    /// The request failed with this failure class.
    case failed(FailureClass)
}

/// Issues `POST /search` and stores the results as islands (implemented by the account runtime over FabricAPI
/// and FabricSync, DC 14.9).
package protocol ServerSearchSource: Sendable {
    /// One page of results for `request`.
    func search(_ request: ServerSearchRequest) async throws(ServerSearchFailure) -> ServerSearchPage
}

/// Which rooms of a scope a server search covers: the unencrypted rooms (`room_encryption.state = 1`; a room of
/// unknown encryption is left out, since the server never searches encrypted rooms, `search.md`, and Fabric never
/// names one with a typed term) whose coverage is `gapsRemain`.
///
/// The one definition of that rule: every local page carries its scope's eligible rooms (`SearchPage.serverRooms`),
/// and the agents' server search (`AccountServerSearch`) reads the same rooms for the request's filter, so a scope of
/// encrypted rooms never sends a search that would find nothing (CR-W6-15). The window never searches the server
/// (OWNER-7).
package enum ServerSearchRooms {
    /// The eligible rooms of `scope` in `snapshot`, sorted by room ID.
    package static func eligible(in scope: SearchScope, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RoomId] {
        var candidates: [RoomId] = []
        switch scope {
        case .account:
            for nid in try snapshot.query(GapsRemainQuery.all, NoBindings()) {
                if case .interned(let room) = try snapshot.identifier(of: nid) {
                    candidates.append(room)
                }
            }
        case .rooms(let rooms):
            for room in rooms.rooms {
                if case .interned(let nid) = try snapshot.lookup(room), try !snapshot.query(EligibleRoomQuery.one, nid).isEmpty {
                    candidates.append(room)
                }
            }
        }
        return candidates.sorted { $0.rawValue < $1.rawValue }
    }
}

/// Every unencrypted room whose coverage is `gapsRemain`.
enum GapsRemainQuery: StoreQuery {
    /// Every room.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The rooms.
    typealias Row = RoomNid

    /// The SQL.
    var sql: StaticString {
        """
        SELECT c.room_nid FROM search_coverage AS c JOIN room_encryption AS e ON e.room_nid = c.room_nid
        WHERE c.reaches_start = 1 AND e.state = 1 ORDER BY c.room_nid
        """
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Whether one room is unencrypted with coverage `gapsRemain` (a room without a coverage row counts).
enum EligibleRoomQuery: StoreQuery {
    /// By room.
    case one

    /// The room.
    typealias Bindings = RoomNid
    /// The room, when eligible.
    typealias Row = RoomNid

    /// The SQL.
    var sql: StaticString {
        """
        SELECT e.room_nid FROM room_encryption AS e LEFT JOIN search_coverage AS c ON c.room_nid = e.room_nid
        WHERE e.room_nid = ? AND e.state = 1 AND coalesce(c.reaches_start, 1) = 1
        """
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}
