internal import FabricCore
internal import FabricStore

/// Today's engine answering the seam's pages (step A2): the typed text through one view's `SearchSession`, newest
/// first whatever the sort, within the conversations both the scope and the asker's visibility keep, its cursor
/// encoded in the seam's cursor and bound to today's engine.
///
/// Today's engine has no snapshot and no ranking: every answer says `.everyMatch`, an empty file salt and the order it
/// used, newest first, whatever sort was asked; its marks are the query's terms (or the server's highlights). A cursor of the search file is refused (`cursorExpired`), so a
/// list is never continued by the other engine.
struct BlindIndexPager: MessageSearchPaging {
    /// The view's session.
    let session: SearchSession

    /// One page of `request`.
    func page(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageOutcome {
        guard let scope = Self.scope(of: request) else {
            return .page(Self.answer(hits: [], next: nil, coverage: SearchCoverageReport(searched: 0, incomplete: [], preparing: nil), work: nil))
        }
        let query = SearchQuery(text: request.typed, scope: scope, sequence: request.sequence)
        let outcome: SearchOutcome
        if let after = request.after {
            guard after.engine == .blindIndex, let cursor = Self.cursor(from: after.token) else {
                throw .cursorExpired
            }
            outcome = try await session.nextPage(query, after: cursor)
        } else {
            outcome = try await session.firstPage(query)
        }
        guard case .page(let page) = outcome else {
            return .superseded
        }
        let next: MessagePageCursor? =
            switch page.continuation {
            case .more(let cursor): MessagePageCursor(engine: .blindIndex, snapshot: Self.snapshot, token: Self.token(of: cursor))
            case .end: nil
            }
        return .page(Self.answer(hits: page.hits.map(Self.hit), next: next, coverage: Self.report(page.coverage), work: page.work))
    }

    /// Today's engine cannot count.
    func counts(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageCounts? { nil }

    /// Today's engine has no snapshot of its own.
    static let snapshot = MessagePageMoment(file: [], mark: 0)

    /// The scope narrowed to what the asker may see; nil when nothing is left.
    static func scope(of request: MessagePageRequest) -> SearchScope? {
        switch (request.scope, request.visible) {
        case (let scope, .everything):
            return scope
        case (.account, .only(let visible)):
            return try? .rooms(SearchRooms(visible))
        case (.rooms(let rooms), .only(let visible)):
            return try? .rooms(SearchRooms(rooms.rooms.intersection(visible)))
        }
    }

    /// An answer of today's engine.
    static func answer(hits: [MessagePageHit], next: MessagePageCursor?, coverage: SearchCoverageReport, work: SearchPageWork?) -> MessagePageAnswer {
        MessagePageAnswer(
            answeredBy: .blindIndex, sort: .newest, hits: hits, next: next, snapshot: snapshot, ranked: .everyMatch, coverage: coverage, withheld: 0,
            work: MessagePageWork(statementSteps: work?.statementSteps ?? 0, pageRequests: 0, matchesExamined: work?.candidatesExamined ?? 0))
    }

    /// A hit of today's engine: what its index knows, no sender, thread or kinds.
    static func hit(_ hit: SearchHit) -> MessagePageHit {
        let marks: MessageHitMarks =
            switch hit.emphasis {
            case .queryTerms: .queryTerms
            case .serverHighlights(let words): .serverHighlights(words)
            }
        return MessagePageHit(
            event: hit.event, room: hit.room, sender: nil, threadRoot: nil, kinds: [], text: hit.text, key: hit.key, score: nil, marks: marks,
            standing: .current)
    }

    /// The coverage today's page read, conversation by conversation.
    static func report(_ coverage: [RoomId: SearchCoverage]) -> SearchCoverageReport {
        let incomplete = coverage.compactMap { room, facts -> SearchConversationCoverage? in
            guard facts.history == .gapsRemain || facts.waitingForKeys > 0 || facts.indexing > 0 || facts.unindexable > 0 else {
                return nil
            }
            return SearchConversationCoverage(
                room: room, history: facts.history, searchedBack: nil, waitingForKeys: facts.waitingForKeys, queued: facts.indexing,
                unreadable: facts.unindexable, cut: 0)
        }
        return SearchCoverageReport(searched: coverage.count, incomplete: incomplete.sorted { $0.room.rawValue < $1.room.rawValue }, preparing: nil)
    }

    /// Today's cursor as bytes: its group, then the key below which it continues.
    static func token(of cursor: SearchCursor) -> [UInt8] {
        let group: UInt8 =
            switch cursor.group {
            case .wholeWords: 0
            case .wordBeginnings: 1
            }
        let bits = UInt64(bitPattern: cursor.below.rawValue)
        return [group] + (0..<8).map { UInt8(truncatingIfNeeded: bits >> (56 - 8 * $0)) }
    }

    /// Today's cursor from its bytes; nil for bytes it did not write.
    static func cursor(from token: [UInt8]) -> SearchCursor? {
        guard token.count == 9 else {
            return nil
        }
        let group: ResultGroup
        switch token[0] {
        case 0: group = .wholeWords
        case 1: group = .wordBeginnings
        default: return nil
        }
        let bits = token[1...].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        return SearchCursor(group: group, below: SearchDocKey(rawValue: Int64(bitPattern: bits)))
    }
}
