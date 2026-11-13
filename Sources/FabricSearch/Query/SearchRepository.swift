internal import FabricCore
internal import FabricStore

/// Runs one page of a query on a reader snapshot (DC 14.5 "Candidates" and "Post-filter").
///
/// Candidates come from FTS5 in rowid order, newest message first, `candidateBatch` at a time below the cursor;
/// each candidate's document is read by primary key, its sealed text opened and normalised, and kept when every
/// term is a substring; a server notice its room ignores is dropped first (`NoticeVisibility`). The page stops at
/// `pageSize` verified hits; its cursor is the last candidate examined, so the next page starts exactly below it.
/// Between batches the caller's `shouldStop` is consulted, which is how a
/// newer query of the same view, or task cancellation, stops this one (SEARCH-05, SEARCH-10).
struct SearchRepository {
    /// Candidates read per FTS5 statement.
    static let candidateBatch = 128

    /// Verified hits per page.
    let pageSize: Int

    /// One page of `query` below `cursor`, or nil when `shouldStop` asked to stop.
    func page(
        _ query: SearchQuery, below cursor: SearchCursor?, shouldStop: () -> Bool, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> SearchPage? {
        let blind = BlindTokenizer(key: try snapshot.derivedKey(.searchIndex))
        let scopeRooms: [RoomId] =
            switch query.scope {
            case .account: []
            case .rooms(let rooms): rooms.rooms.sorted { $0.rawValue < $1.rawValue }
            }
        let plan = QueryPlanner(blind: blind).plan(query.text.searchCharacters, roomTokens: scopeRooms.map(blind.roomToken))
        let coverage = try Self.coverage(of: query.scope, in: snapshot)
        let serverRooms = try ServerSearchRooms.eligible(in: query.scope, snapshot: snapshot)
        guard case .expression(let expression) = plan.match else {
            return SearchPage(
                hits: [], coverage: coverage, serverRooms: serverRooms, continuation: .end,
                work: SearchPageWork(candidateBatches: 0, candidatesExamined: 0, statementSteps: snapshot.statementSteps))
        }
        var hits: [SearchHit] = []
        var notices = NoticeVisibility()
        var below = cursor?.below.rawValue ?? Int64.max
        var batches = 0
        var examined = 0
        while true {
            if shouldStop() {
                return nil
            }
            let batch = try snapshot.query(CandidateQuery.below, Parameters(expression, below, Int64(Self.candidateBatch)))
            batches &+= 1
            let lastBatch = batch.count < Self.candidateBatch
            for (offset, candidate) in batch.enumerated() {
                below = candidate
                examined &+= 1
                guard let hit = try verify(candidate, terms: plan.terms, notices: &notices, in: snapshot) else {
                    continue
                }
                hits.append(hit)
                if hits.count == pageSize {
                    let exhausted = lastBatch && offset == batch.count - 1
                    let continuation: SearchContinuation =
                        exhausted ? .end : .more(SearchCursor(below: SearchDocKey(rawValue: below)))
                    return SearchPage(
                        hits: hits, coverage: coverage, serverRooms: serverRooms, continuation: continuation,
                        work: SearchPageWork(candidateBatches: batches, candidatesExamined: examined, statementSteps: snapshot.statementSteps))
                }
            }
            if lastBatch {
                return SearchPage(
                    hits: hits, coverage: coverage, serverRooms: serverRooms, continuation: .end,
                    work: SearchPageWork(candidateBatches: batches, candidatesExamined: examined, statementSteps: snapshot.statementSteps))
            }
        }
    }

    /// The hit of one candidate, or nil when its text does not hold every term (a collision or trigrams that do
    /// not meet), the candidate has no document any more, it is a server notice its room ignores (DC 14.2), or its
    /// sender is one the account ignores (DC 9.9: a blocked person's messages are hidden everywhere they would show,
    /// and show again once unblocked, so the index keeps them), which then takes no place on the page.
    private func verify(
        _ candidate: Int64, terms: [SearchTerm], notices: inout NoticeVisibility, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> SearchHit? {
        guard let document = try snapshot.query(DocumentByKeyQuery.byKey, candidate).first,
            try !notices.hides(document.kind, in: document.room, store: snapshot),
            try snapshot.query(IgnoredSenderOfEventQuery.ofEvent, document.event).isEmpty
        else {
            return nil
        }
        let bytes = try snapshot.unseal(document.text, column: SearchDocText.column, rowKey: SearchDocText.rowKey(document.event))
        let text = String(decoding: bytes, as: UTF8.self)
        guard PostFilter.matches(SearchNormalizer.normalize(text), terms: terms),
            case .interned(let event) = try snapshot.identifier(of: document.event),
            case .interned(let room) = try snapshot.identifier(of: document.room)
        else {
            return nil
        }
        return SearchHit(event: event, room: room, key: document.key, text: UserText(text), kind: .message, emphasis: .queryTerms)
    }

    /// The coverage of every room in scope; a room the index never touched has the untouched coverage.
    static func coverage(of scope: SearchScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> [RoomId: SearchCoverage]
    {
        var result: [RoomId: SearchCoverage] = [:]
        switch scope {
        case .account:
            for row in try snapshot.query(AllCoverageQuery.all, NoBindings()) {
                if case .interned(let room) = try snapshot.identifier(of: row.room) {
                    result[room] = row.coverage
                }
            }
        case .rooms(let rooms):
            for room in rooms.rooms {
                guard case .interned(let nid) = try snapshot.lookup(room), let row = try snapshot.query(CoverageQuery.ofRoom, nid).first
                else {
                    result[room] = .untouched
                    continue
                }
                result[room] = row.coverage
            }
        }
        return result
    }
}

/// Whether an event's sender is one the account ignores (local and server hits alike).
enum IgnoredSenderOfEventQuery: StoreQuery {
    /// One event.
    case ofEvent

    /// The event.
    typealias Bindings = EventNid
    /// A row exists when the sender is ignored.
    typealias Row = Int64

    /// The SQL; `ignored_user` is keyed by the user.
    var sql: StaticString { "SELECT 1 FROM event AS e JOIN ignored_user AS i ON i.user_nid = e.sender_nid WHERE e.event_nid = ?1" }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
    /// Once per query candidate.
    var heat: StatementHeat { .hot }
}

/// The FTS5 candidates of a MATCH expression below a key, newest message first.
enum CandidateQuery: StoreQuery {
    /// One batch.
    case below

    /// The MATCH expression, the exclusive upper key, the batch size.
    typealias Bindings = Parameters<String, Int64, Int64>
    /// A document key.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT rowid FROM search_fts WHERE search_fts MATCH ? AND rowid < ? ORDER BY rowid DESC LIMIT ?"
    }
    /// `search`.
    var module: SchemaModuleID { .search }
    /// Once per batch of every keystroke's query.
    var heat: StatementHeat { .hot }
}
