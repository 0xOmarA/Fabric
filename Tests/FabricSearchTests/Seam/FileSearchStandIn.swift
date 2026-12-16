import FabricCore
@testable import FabricSearch
import FabricStore
import Synchronization

/// Requests through the seam, as the window would make them.
enum SeamRequests {
    /// The first page of `text` in `scope`, seen by `visible`, as sequence `sequence`.
    static func first(
        _ text: String, scope: SearchScope = .account, visible: SearchVisibility = .everything, sequence: UInt64 = 1
    ) -> MessagePageRequest {
        MessagePageRequest(
            typed: UserText(text), query: StructuredQuery(requirements: []), sort: .relevance, scope: scope, visible: visible, after: nil,
            sequence: sequence)
    }

    /// The page of `text` after `cursor`.
    static func next(_ text: String, after cursor: MessagePageCursor, scope: SearchScope = .account, sequence: UInt64 = 1) -> MessagePageRequest {
        MessagePageRequest(
            typed: UserText(text), query: StructuredQuery(requirements: []), sort: .relevance, scope: scope, visible: .everything, after: cursor,
            sequence: sequence)
    }

    /// Every page of `text` from `pager`, each page's events and engine, with `between` run after the first page.
    static func everyPage(
        _ text: String, of pager: any MessageSearchPaging, between: () async -> Void = {}
    ) async throws -> [(engine: SearchEngineChoice, events: [EventId])] {
        guard case .page(var answer) = try await pager.page(first(text)) else {
            throw SearchStoreError.superseded
        }
        var pages = [(engine: answer.answeredBy, events: answer.hits.map(\.event))]
        await between()
        while let cursor = answer.next {
            guard case .page(let next) = try await pager.page(SeamRequests.next(text, after: cursor)) else {
                throw SearchStoreError.superseded
            }
            answer = next
            pages.append((engine: answer.answeredBy, events: answer.hits.map(\.event)))
        }
        return pages
    }
}

final class StandInFileSearch: SearchFileSearch {
    /// The first page's events.
    static let firstEvents = [TestIDs.event("file-1"), TestIDs.event("file-2")]
    /// The second page's events.
    static let secondEvents = [TestIDs.event("file-3")]
    /// The coverage every answer of the file carries.
    static let coverage = SearchCoverageReport(
        searched: 1,
        incomplete: [
            SearchConversationCoverage(
                room: TestIDs.room("file-room"), history: .gapsRemain, searchedBack: nil, waitingForKeys: 0, queued: 0, unreadable: 0, cut: 3)
        ],
        preparing: SearchPreparing(searchable: 62, total: 100))

    /// A document key at `milliseconds`.
    static func key(_ milliseconds: Int64) -> SearchDocKey {
        SearchDocKey(milliseconds: ClampedTimestamp(milliseconds, receivedBy: SearchStore.receiveLimit), tie: 0)
    }

    /// Whether every scope is covered.
    private let covering: Mutex<Bool>
    /// The scopes and visibilities the gate asked about, in order.
    private let asked = Mutex<[(SearchScope, SearchVisibility)]>([])
    /// Pages answered.
    private let answered = Mutex(0)

    /// Whether it answers before it covers: the file exists and its move has begun.
    private let answering: Bool

    /// A stand-in that covers every scope when `covering`, and answers before that when `answering`.
    init(covering: Bool, answering: Bool = false) {
        self.covering = Mutex(covering)
        self.answering = answering
    }

    /// Whatever it was made with.
    var answers: Bool {
        get async { answering }
    }

    /// Turns the coverage: the move reaching the end of the scope.
    func turn(covering: Bool) {
        self.covering.withLock { $0 = covering }
    }

    /// The questions the gate asked.
    var questions: [(SearchScope, SearchVisibility)] { asked.withLock { $0 } }

    /// The pages it answered.
    var pagesAnswered: Int { answered.withLock { $0 } }

    /// Whatever the switch says, recording the question.
    func covers(_ scope: SearchScope, visible: SearchVisibility) async -> Bool {
        asked.withLock { $0.append((scope, visible)) }
        return covering.withLock { $0 }
    }

    static let correction = SearchSuggestedWord(word: UserText("pricing"), messages: 70, distance: 1)

    /// One correction, whatever was typed.
    func corrections(of typed: UserText, visible: SearchVisibility) async throws(SearchFailure) -> [SearchSuggestedWord] {
        [Self.correction]
    }

    /// The counts every query of the file has.
    static let counts = MessagePageCounts(conversations: [TestIDs.room("file-room"): 3], senders: [SearchStore.alice: 3], total: 3, exact: true)

    func counts(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageCounts? {
        StandInFileSearch.counts
    }

    /// A page of fixed events.
    func page(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageOutcome {
        answered.withLock { $0 += 1 }
        let snapshot = MessagePageMoment(file: [7, 7], mark: 99)
        let second = request.after != nil
        if let after = request.after, after.engine != .searchFile {
            throw .cursorExpired
        }
        let events = second ? StandInFileSearch.secondEvents : StandInFileSearch.firstEvents
        let hits = events.enumerated().map { index, event in
            MessagePageHit(
                event: event, room: TestIDs.room("file-room"), sender: SearchStore.alice, threadRoot: nil, kinds: [], text: UserText("pricing"),
                key: StandInFileSearch.key(Int64(100 - index)), score: 1,
                marks: .spans([]), standing: .current)
        }
        let next = second ? nil : MessagePageCursor(engine: .searchFile, snapshot: snapshot, token: [1])
        return .page(
            MessagePageAnswer(
                answeredBy: .searchFile, sort: request.sort, hits: hits, next: next, snapshot: snapshot, ranked: .everyMatch, coverage: StandInFileSearch.coverage,
                withheld: 0, work: MessagePageWork(statementSteps: 0, pageRequests: 0, matchesExamined: 0)))
    }
}
