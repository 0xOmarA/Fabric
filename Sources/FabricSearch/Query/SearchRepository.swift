internal import FabricCore
internal import FabricStore

/// Newest during recovery. The sealed file handles normal search. This scan walks existing
/// coverage rows by time, then checks the authoritative event in the same reader snapshot.
struct SearchRepository {
    static let candidateBatch = 64
    let pageSize: Int
    let classifier: SearchClassifier
    let ranges: RecoveryRanges?

    func page(
        _ query: SearchQuery, below cursor: SearchCursor?, shouldStop: () -> Bool, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> SearchPage? {
        let key = try snapshot.derivedKey(.searchIndex)
        let terms = QueryParser.terms(of: query.text.searchCharacters)
        let coverage = try Self.coverage(of: query.scope, in: snapshot)
        var rooms: Set<RoomNid>?
        if case .rooms(let scope) = query.scope {
            rooms = []
            for room in scope.rooms {
                if case .interned(let nid) = try snapshot.lookup(room) { rooms?.insert(nid) }
            }
        }
        var hits: [MessagePageHit] = []
        var access: [RoomId: RoomVerdict] = [:]
        var notices = NoticeVisibility()
        var examined = 0
        func finished(_ continuation: SearchContinuation, steps: Int64) -> SearchPage {
            SearchPage(
                hits: hits, coverage: coverage, continuation: continuation,
                work: SearchPageWork(candidatesExamined: examined, statementSteps: steps))
        }
        guard rooms?.isEmpty != true else { return finished(.end, steps: snapshot.statementSteps) }
        let usable = try ranges?.current(in: snapshot) == true ? ranges : nil
        var groups: [ResultGroup] = cursor?.group == .wordBeginnings ? [] : [.wholeWords]
        if terms.contains(where: { $0.matching == .wordBeginning }) { groups.append(.wordBeginnings) }
        for group in groups {
            let probes = RecoveryHint.probes(terms, group: group, key: key)
            guard !probes.isEmpty else { continue }
            let startAt = cursor?.group == group ? (cursor?.below.rawValue ?? Int64.max) : Int64.max
            let spans = usable?.candidates(for: probes, below: startAt) ?? [Int64.min..<startAt]
            for span in spans {
                var below = span.upperBound
                while true {
                    if shouldStop() { return nil }
                    let room = rooms?.count == 1 ? rooms?.first : nil
                    let batch = try snapshot.query(
                        room == nil ? Candidates.account : .room,
                        Parameters(probes[0], probes[1], probes[2], below, Int64(Self.candidateBatch), room, span.lowerBound))
                    for (index, document) in batch.enumerated() {
                        below = document.key.rawValue
                        guard rooms?.contains(document.room) != false else { continue }
                        examined += 1
                        guard let hit = try verify(document, group: group, terms: terms, access: &access, notices: &notices, in: snapshot) else {
                            continue
                        }
                        hits.append(hit)
                        if hits.count == pageSize {
                            let exhausted = batch.count < Self.candidateBatch && index == batch.count - 1 && group == groups.last && span == spans.last
                            return finished(exhausted ? .end : .more(SearchCursor(group: group, below: document.key)), steps: snapshot.statementSteps)
                        }
                    }
                    if batch.count < Self.candidateBatch { break }
                }
            }
        }
        return finished(.end, steps: snapshot.statementSteps)
    }

    private func verify(
        _ document: StoredDocument, group: ResultGroup, terms: [SearchTerm], access: inout [RoomId: RoomVerdict],
        notices: inout NoticeVisibility, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> MessagePageHit? {
        guard case .interned(let room) = try snapshot.identifier(of: document.room),
            case .readable(let standing) = try StoreSearchAuthority.access(to: room, rooms: &access, in: snapshot),
            try snapshot.query(SearchRepositorySQL.ignoredSender, document.event).isEmpty,
            case .indexable(let current, let text, let kind) = try classifier.classify(document.event, in: snapshot),
            current.room == document.room, current.version == document.version,
            try !notices.hides(kind, in: current.room, store: snapshot),
            PostFilter.group(of: SearchNormalizer.normalize(text), terms: terms) == group,
            case .interned(let event) = try snapshot.identifier(of: document.event)
        else {
            return nil
        }
        return MessagePageHit(
            event: event, room: room, sender: nil, threadRoot: nil, kinds: [], text: UserText(text), key: document.key, score: nil,
            marks: .queryTerms, standing: standing)
    }

    static func coverage(of scope: SearchScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> [RoomId: SearchCoverage]
    {
        var result: [RoomId: SearchCoverage] = [:]
        switch scope {
        case .account:
            let unfinishedThreads = try ThreadHistoryWork.incompleteSearchRooms(in: snapshot)
            let mainGaps = Set(try snapshot.query(MainHistoryGapsQuery.rooms, nil))
            for row in try snapshot.query(SearchCoverageSQL.all, NoBindings()) {
                if case .interned(let room) = try snapshot.identifier(of: row.room) {
                    result[room] = row.coverage.with(
                        hasHistoryGap: unfinishedThreads.contains(room) || mainGaps.contains(row.room))
                }
            }
        case .rooms(let rooms):
            for room in rooms.rooms {
                guard case .interned(let nid) = try snapshot.lookup(room) else {
                    result[room] = .untouched
                    continue
                }
                let stored = try snapshot.query(SearchCoverageSQL.byRoom, nid).first?.coverage ?? .untouched
                var hasHistoryGap = try !snapshot.query(MainHistoryGapsQuery.room, nid).isEmpty
                if !hasHistoryGap {
                    hasHistoryGap = try ThreadHistoryWork.hasIncompleteSearch(in: nid, snapshot: snapshot)
                }
                result[room] = stored.with(hasHistoryGap: hasHistoryGap)
            }
        }
        return result
    }
}

/// The first item can be the room's beginning even though a limited sync left a later gap.
private enum MainHistoryGapsQuery: StoreQuery, SyncStatement {
    case rooms
    case room

    typealias Bindings = RoomNid?
    typealias Row = RoomNid

    var sql: StaticString {
        switch self {
        case .rooms:
            """
            SELECT DISTINCT s.room_nid FROM timeline_gap AS g
            JOIN timeline_sequence AS s ON s.sequence_id = g.sequence_id
            WHERE ?1 IS NULL AND s.role = 1 AND g.cause <> 6
            """
        case .room:
            """
            SELECT s.room_nid FROM timeline_sequence AS s JOIN timeline_gap AS g ON g.sequence_id = s.sequence_id
            WHERE s.room_nid = ?1 AND s.role = 1 AND g.cause <> 6 LIMIT 1
            """
        }
    }
}

/// Search candidates and ignored senders.
enum SearchRepositorySQL {
    /// Whether an event's sender is one the account ignores.
    /// Once per query candidate.
    /// Binds the event.
    /// A row exists when the sender is ignored.
    /// `ignored_user` is keyed by the user.
    static let ignoredSender: some StoreQuery<EventNid, Int64> = SyncModule.query(
        "SELECT 1 FROM event AS e JOIN ignored_user AS i ON i.user_nid = e.sender_nid WHERE e.event_nid = ?1"
    )
}

/// Keep the single-room case on search_doc_room, including when only one room is visible.
private enum Candidates: StoreQuery, SearchStatement {
    case account
    case room

    typealias Bindings = Parameters<[UInt8], [UInt8], [UInt8], Int64, Int64, RoomNid?, Int64>
    typealias Row = StoredDocument

    var sql: StaticString {
        switch self {
        case .account:
            """
            SELECT doc_id, event_nid, room_nid, content_version, hint, legacy_kind
            FROM search_doc WHERE doc_id < ?4 AND doc_id >= ?7 AND ?6 IS NULL
              AND (legacy_kind <> 0 OR (instr(hint, ?1) AND instr(hint, ?2) AND instr(hint, ?3)))
            ORDER BY doc_id DESC LIMIT ?5
            """
        case .room:
            """
            SELECT doc_id, event_nid, room_nid, content_version, hint, legacy_kind
            FROM search_doc WHERE room_nid = ?6 AND doc_id < ?4 AND doc_id >= ?7
              AND (legacy_kind <> 0 OR (instr(hint, ?1) AND instr(hint, ?2) AND instr(hint, ?3)))
            ORDER BY doc_id DESC LIMIT ?5
            """
        }
    }
}
