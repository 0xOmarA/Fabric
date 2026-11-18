import FabricCore
import FabricStore
import FabricTestSearchQuality
import Foundation
import Synchronization
@testable import FabricSearch

/// Any engine behind the seam (`docs/research/search-spec-proposal.md#the-search-engine-contract`): the yardstick's questions asked through an
/// account's `AccountMessageSearch` and its pages (`MessageSearchPaging`), exactly as the window and the tool will ask
/// them, so the run that turns the switch measures the path a person's search takes, gate included.
///
/// Today's engine through the seam reads `TodaysSearch`'s own store, so the two can never be built from different
/// data: whatever the corpus writes for today's search, the seam searches. `SeamYardstickTests` then proves the seam
/// adds nothing: the same answers, question by question. The search file's engine comes through the same adapter
/// over a store of the corpus as events (the yardstick author's `CorpusEventStore`) once the writer's live index and
/// the move run on it.
final class SeamSearch: SearchEngineUnderTest {
    /// The account's message search.
    private let search: any AccountMessageSearch
    /// The corpus message of each event.
    private let messages: [EventId: MessageID]
    /// The text of each message, for today's marks.
    private let texts: [MessageID: String]
    /// The structured query of a typed text.
    private let structured: @Sendable (String) -> StructuredQuery
    /// Cursors handed out, by token.
    private let cursors = Mutex<[String: MessagePageCursor]>([:])

    /// The engines `engines` choose over `todays`' store.
    static func make(
        over todays: TodaysSearch, engines: MessageSearchEngines,
        structured: @escaping @Sendable (String) -> StructuredQuery = { _ in StructuredQuery(requirements: []) }
    ) throws -> SeamSearch {
        let parts = AccountSearchParts(
            account: try AccountKey("0123456789abcdef0123456789abcdef"), user: try UserId("@viewer:yardstick.test"), readers: todays.readers,
            damage: QuietDamage())
        return SeamSearch(search: engines.account(parts), messages: todays.messages, texts: todays.texts, structured: structured)
    }

    /// A search through `search`.
    private init(
        search: any AccountMessageSearch, messages: [EventId: MessageID], texts: [MessageID: String], structured: @escaping @Sendable (String) -> StructuredQuery
    ) {
        self.search = search
        self.messages = messages
        self.texts = texts
        self.structured = structured
    }

    /// One page, through a new view's pages (each question is its own search, as a person's next search is).
    func page(_ request: YardstickRequest) async throws -> YardstickPage {
        let after: MessagePageCursor?
        if let token = request.after {
            guard let cursor = cursors.withLock({ $0[token.token] }) else {
                throw TodaysSearchFailure.unknownCursor
            }
            after = cursor
        } else {
            after = nil
        }
        let sort: SearchSort =
            switch request.order {
            case .relevant: .relevance
            case .newest: .newest
            case .oldest: .oldest
            }
        let pageRequest = MessagePageRequest(
            typed: UserText(request.query), query: structured(request.query), sort: sort, scope: .account, visible: .everything, after: after,
            sequence: 1)
        guard case .page(let answer) = try await search.pager().page(pageRequest) else {
            throw TodaysSearchFailure.superseded
        }
        let hits = answer.hits.compactMap { hit -> YardstickHit? in
            guard let message = messages[hit.event] else {
                return nil
            }
            return YardstickHit(message: message, marks: marks(of: hit, message: message, query: request.query))
        }
        var next: YardstickCursor?
        if let cursor = answer.next {
            let token = YardstickCursor(token: UUID().uuidString)
            cursors.withLock { $0[token.token] = cursor }
            next = token
        }
        let work = CountedWork(
            examined: answer.work.matchesExamined, steps: answer.work.statementSteps, pageRequests: answer.work.pageRequests,
            matchesScored: answer.work.matchesExamined)
        let coverage = answer.coverage.incomplete.compactMap { room -> YardstickCoverage? in
            guard room.history == .gapsRemain || room.waitingForKeys > 0, let id = TodaysSearch.conversation(of: room.room) else {
                return nil
            }
            return YardstickCoverage(conversation: id, searchedBackTo: nil, waitingForKeys: room.waitingForKeys, neverReadable: 0)
        }.sorted { $0.conversation < $1.conversation }
        return YardstickPage(hits: hits, next: next, work: work, coverage: coverage)
    }

    /// What a card marks: the engine's spans, or today's terms found again in the text.
    private func marks(of hit: MessagePageHit, message: MessageID, query: String) -> [MarkedRange] {
        switch hit.marks {
        case .spans(let spans): spans.map { MarkedRange(start: $0.range.lowerBound, length: $0.range.count) }.sorted()
        case .queryTerms, .serverHighlights: TodaysSearch.marks(in: texts[message] ?? "", query: query)
        }
    }
}

/// A damage sink that keeps nothing.
private struct QuietDamage: SearchDamageSink {
    /// Nothing.
    func damaged(_ target: SearchRebuildTarget) async {}
}
