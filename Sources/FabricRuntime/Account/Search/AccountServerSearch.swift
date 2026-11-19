package import FabricAPI
package import FabricCore
package import FabricSearch
internal import FabricStore
package import FabricSync

/// "Search older messages on the server" of one lease (DC 14.9, SEARCH-08/10): FabricSearch's `ServerSearchSource`
/// over the generated `search` endpoint and FabricSync's island merge, which the runtime alone sees together (G2).
///
/// Each page is one `POST /search` (`ServerSearchWire`) of up to `ServerSearchRequest.resultLimit` results; its results
/// and their context are stored as islands with `Arrival.serverSearch` through the lease's writer
/// (`ServerSearchIslands`), `ServerSearchRequest.resultsPerCommit` results to a commit, where `SearchIndex` indexes
/// them inline, so opening a result needs no further request and the next local query finds it. A result of
/// a room the request did not name is left out. The page carries the server's `highlights` and the instant it
/// arrived by, which `ServerSearchHitReader` needs to list every result by event ID (CR-W6-14). A failed request or
/// commit is one typed failure, shown once by the pager, and carries no URL, token or term (SEARCH-10); an answer
/// FabricNet classifies as `rejected(.unrecognized, status:)` (`M_UNRECOGNIZED`, a bare 404 or 405, a 501) is
/// `ServerSearchFailure.unrecognized`, a server that does not search (CR-W6-15).
///
/// ```swift
/// let source = runtime.serverSearch(sender: sender, time: time)
/// let pager = ServerSearchPager(source: source, term: text, rooms: eligible)
/// ```
package struct AccountServerSearch: ServerSearchSource {
    /// The coordinator.
    private let sender: any RequestSender
    /// The account the requests are sent for.
    private let scope: RequestScope
    /// The island merge of each page.
    private let islands: ServerSearchIslands

    /// A source for `account` storing its pages through `islands`.
    package init(sender: any RequestSender, account: AccountKey, islands: ServerSearchIslands) {
        self.sender = sender
        scope = .account(account)
        self.islands = islands
    }

    /// One page: the request, then the islands of its results.
    package func search(_ request: ServerSearchRequest) async throws(ServerSearchFailure) -> ServerSearchPage {
        let trace = TraceID.random()
        let received: Received<SearchResponse>
        do {
            received = try await sender.read(
                ServerSearchWire.endpoint(for: request), scope: scope, options: ReadOptions(base: SendOptions(priority: .userInitiated, trace: trace)))
        } catch {
            throw Self.failure(of: error)
        }
        let events = received.value.searchCategories.roomEvents
        let results = events?.results ?? []
        var stored: [StoredSearchResult] = []
        do {
            var unnamed: [ServerSearchSender] = []
            for start in stride(from: 0, to: results.count, by: ServerSearchRequest.resultsPerCommit) {
                let chunk = Array(results[start..<min(start + ServerSearchRequest.resultsPerCommit, results.count)])
                let page = try await islands.storeNaming(chunk, receivedAt: received.receivedAt, rooms: Set(request.rooms), trace: trace)
                stored += page.results
                for one in page.unnamed where !unnamed.contains(one) {
                    unnamed.append(one)
                }
            }
            let answers = await currentMembers(of: unnamed, trace: trace)
            try await islands.recordCurrent(answers, receivedAt: received.receivedAt, trace: trace)
        } catch {
            throw .failed(error.failureClass(under: .salvageReadOnly))
        }
        let continuation: ServerSearchContinuation = events?.nextBatch.map { .more(ServerSearchBatch(token: $0)) } ?? .end
        let receiveLimit: ServerInstant =
            switch received.serverDate {
            case .known(let instant): instant
            case .confirmedAbsent, .unknown, .unavailable: ServerInstant(milliseconds: Int64.max)
            }
        return ServerSearchPage(
            results: stored.map { ServerSearchResult(event: $0.event, room: $0.room, originServerTimestamp: $0.originServerTimestamp) },
            highlights: (events?.highlights ?? []).map { UserText($0) }, receiveLimit: receiveLimit, continuation: continuation)
    }

    /// The senders a page's results were the first of their rooms to be named by, at most.
    static let askedSenders = 12
    /// The member requests in flight at once, as the resolution of unknown senders allows (attack R3-PERFORMANCE-11).
    static let inFlight = 4

    /// The member events of `senders` (the results' senders this Mac cannot name: the server gave no profile for them, as
    /// tuwunel never does) as the server holds them now, at most `askedSenders` of them, `inFlight` at a time: the
    /// results show their names when they are first listed, not their Matrix IDs (owner report R14). A sender not in
    /// the room, or a request that fails, gives nothing: the result keeps the Matrix ID.
    func currentMembers(of senders: [ServerSearchSender], trace: TraceID) async -> [ServerSearchSenderAnswer] {
        let asked = Array(senders.prefix(Self.askedSenders))
        guard !asked.isEmpty, let type = try? EventType("m.room.member") else {
            return []
        }
        let sender = self.sender
        let scope = self.scope
        let options = ReadOptions(base: SendOptions(priority: .userInitiated, trace: trace))
        return await withTrackedTaskGroup(in: islands.activity, of: ServerSearchSenderAnswer?.self) { group in
            var answers: [ServerSearchSenderAnswer] = []
            var next = 0
            func start() {
                let one = asked[next]
                next += 1
                group.addTask("serverSearch.sender") {
                    let endpoint = GetRoomStateWithKey(roomId: one.room, eventType: type, stateKey: StateKey(one.user.rawValue), format: .event)
                    guard let value = try? await sender.read(endpoint, scope: scope, options: options).value else {
                        return nil
                    }
                    return ServerSearchSenderAnswer(sender: one, value: value)
                }
            }
            while next < min(Self.inFlight, asked.count) {
                start()
            }
            while let answer = await group.next() {
                if let answer {
                    answers.append(answer)
                }
                if next < asked.count {
                    start()
                }
            }
            return answers
        }
    }

    /// The failure of a request: a server that does not search, else the failure's class.
    static func failure(of error: NetworkFailure) -> ServerSearchFailure {
        if case .rejected(.unrecognized, _) = error {
            return .unrecognized
        }
        return .failed(error.failureClass ?? .outcomeUnknown)
    }
}
