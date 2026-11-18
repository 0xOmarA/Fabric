import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricRuntime
import FabricSearch
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// One search model over local and server history (DC 14.1, 14.9, SEARCH-08), against tuwunel's `POST /search`.
@Suite(.serialized, .scratchDirectory, .scenarioAudit)
struct ServerSearchIntegrationTests {
    /// A room's twelve "budget review" messages are on tuwunel; Fabric stored only the newest six (and a sticker the
    /// server's search never covers). The local page finds the six and the sticker; the room is eligible for server
    /// search (unencrypted, history not reaching the start); tuwunel's results, fetched through the generated
    /// endpoint and stored as the account runtime's islands store them, are read back by event ID and merged (DC 14.5
    /// "Server hits", 14.9): the local hits keep their order, the six stored messages at their local places, once each,
    /// labelled `.both` with the server's highlights; the six older ones only the server found follow them, newest
    /// first, labelled `.server` (the "On Server" chip); the sticker unlabelled (local only); nothing twice. Mistake
    /// caught: a merge that re-sorts the local hits or puts a server-only hit among them.
    @Test func mergedLocalAndServerResultsLabelledAndDeduped() async throws {
        try await ScenarioServer.with(.standard) { server, _ in
            // Arrange
            let alice = try await server.registerUser(prefix: "alice")
            let executor = try EndpointExecutor(server: server)
            let room = try await executor.expect(CreateRoom(request: CreateRoomRequest(name: "Budgets", preset: .privateChat)), as: alice).roomId
            var sent: [EventId] = []
            for index in 0..<12 {
                let content = JSONObject(members: [.init(key: "msgtype", value: "m.text"), .init(key: "body", value: .string("budget review \(index)"))])
                sent.append(
                    try await executor.expect(
                        SendMessage(roomId: room, eventType: try EventType("m.room.message"), txnId: TransactionId.generate(), content: content),
                        as: alice
                    ).eventId)
            }
            let sticker = try await executor.expect(
                SendMessage(
                    roomId: room, eventType: try EventType("m.sticker"), txnId: TransactionId.generate(),
                    content: JSONObject(members: [.init(key: "body", value: "budget review sticker"), .init(key: "url", value: "mxc://fabric.test/s")])),
                as: alice
            ).eventId
            let history = try await executor.expect(GetRoomEvents(roomId: room, dir: .b, limit: 50), as: alice)
            let stored = history.chunk.compactMap { received -> StoredItem? in
                guard case .valid(let event, let raw) = received.event,
                    event.eventId == sticker || sent.suffix(6).contains(event.eventId)
                else {
                    return nil
                }
                return StoredItem(event: event, raw: raw)
            }
            let local = try await LocalSearchStore.make(owner: alice.userID)
            try await local.store(stored.map(\.event), raw: stored.map(\.raw), in: room)
            let session = SearchSession(readers: local.readers, damage: IgnoredDamage())
            let source = TuwunelServerSearch(executor: executor, account: alice, local: local)

            // Act
            guard case .page(let page) = try await session.firstPage(SearchQuery(text: UserText("budget review"), scope: .account, sequence: 1)) else {
                throw SearchIntegrationError.superseded
            }
            let eligible = try await local.readers.read { snapshot throws(StoreFailure) in
                try ServerSearchRooms.eligible(in: .account, snapshot: snapshot)
            }.value
            let pager = ServerSearchPager(source: source, term: UserText("budget review"), rooms: eligible)
            var serverResults: [ServerSearchResult] = []
            var serverHits: [SearchHit] = []
            let hitReader = ServerSearchHitReader(readers: local.readers, plaintext: DecryptedPayloadSearchSource())
            pagination: while true {
                switch await pager.next() {
                case .page(let serverPage, _):
                    serverResults += serverPage.results
                    serverHits += try await hitReader.hits(of: serverPage)
                case .end: break pagination
                case .failed(let failure): throw failure
                case .stoppedAfterFailure: throw SearchIntegrationError.stopped
                }
            }
            let merged = SearchMerge.merge(local: page.hits, server: serverHits)
            let labels = SearchMerge.labels(of: serverHits, against: page.hits)
            await local.close()

            // Assert
            #expect(Set(page.hits.map(\.event)) == Set(sent.suffix(6) + [sticker]))
            #expect(eligible == [room])
            #expect(Set(serverResults.map(\.event)) == Set(sent))
            #expect(merged.count == 13)
            #expect(Set(merged.map(\.event)).count == 13)
            #expect(Set(merged.filter { labels[$0.event] == .both }.map(\.event)) == Set(sent.suffix(6)))
            #expect(Set(merged.filter { labels[$0.event] == .server }.map(\.event)) == Set(sent.prefix(6)))
            #expect(merged.filter { labels[$0.event] == nil }.map(\.event) == [sticker])
            let serverOnly = merged.filter { labels[$0.event] == .server }
            #expect(merged.map(\.event) == page.hits.map(\.event) + serverOnly.map(\.event))
            #expect(serverOnly.map(\.key) == serverOnly.map(\.key).sorted(by: >))
            #expect(merged.prefix(page.hits.count).filter { labels[$0.event] == .both }.allSatisfy {
                if case .serverHighlights = $0.emphasis { true } else { false }
            })
            #expect(source.requests.allSatisfy { $0 == ["order_by": "recent", "rooms": room.rawValue, "before": "3", "after": "3"] })
        }
    }
}

/// One event the local store keeps, with tuwunel's bytes.
struct StoredItem: Sendable {
    /// The decoded event.
    let event: TimelineEvent
    /// Its exact bytes.
    let raw: RawJSON
}

/// A `ServerSearchSource` over tuwunel through the generated `search` endpoint that records what each request asked
/// for and stores each page's results (not their context) in the local store before answering, as the account
/// runtime's islands do, so this merge test runs over a store without DC's timeline; the account runtime's
/// `AccountServerSearch` (stored islands) is checked in `AccountServerSearchIntegrationTests`.
final class TuwunelServerSearch: ServerSearchSource {
    /// The executor.
    private let executor: EndpointExecutor
    /// The account.
    private let account: TestAccount
    /// The order, rooms and context limits of every request, as text.
    private let seen = Mutex<[[String: String]]>([])
    /// The store each page's results are written to.
    private let local: LocalSearchStore

    /// A source for `account` storing into `local`.
    init(executor: EndpointExecutor, account: TestAccount, local: LocalSearchStore) {
        self.executor = executor
        self.account = account
        self.local = local
    }

    /// What each request asked for.
    var requests: [[String: String]] { seen.withLock { $0 } }

    /// One page of `POST /search`.
    func search(_ request: ServerSearchRequest) async throws(ServerSearchFailure) -> ServerSearchPage {
        let categories = SearchRequestSearchCategoriesRoomEvents(
            searchTerm: request.term.revealedForTest,
            filter: SearchRequestSearchCategoriesRoomEventsFilter(rooms: request.rooms), orderBy: .recent,
            eventContext: SearchRequestSearchCategoriesRoomEventsEventContext(
                beforeLimit: Int64(ServerSearchRequest.contextBefore), afterLimit: Int64(ServerSearchRequest.contextAfter)))
        seen.withLock {
            $0.append([
                "order_by": "recent", "rooms": request.rooms.map(\.rawValue).joined(separator: ","),
                "before": "\(categories.eventContext?.beforeLimit ?? -1)", "after": "\(categories.eventContext?.afterLimit ?? -1)",
            ])
        }
        let response: SearchResponse
        do {
            response = try await executor.expect(
                Search(nextBatch: request.batch?.token, request: SearchRequest(searchCategories: SearchRequestSearchCategories(roomEvents: categories))),
                as: account)
        } catch {
            throw .failed(.serverTransient)
        }
        let events = response.searchCategories.roomEvents
        let valid = (events?.results ?? []).compactMap { result -> StoredItem? in
            guard case .valid(let event, let raw)? = result.result?.event else {
                return nil
            }
            return StoredItem(event: event, raw: raw)
        }
        for item in valid {
            do {
                try await local.store([item.event], raw: [item.raw], in: item.event.room, setup: .eventsOnly)
            } catch {
                throw .failed(.storageTransient)
            }
        }
        return ServerSearchPage(
            results: valid.map {
                ServerSearchResult(event: $0.event.eventId, room: $0.event.room, originServerTimestamp: $0.event.originServerTimestamp.milliseconds)
            },
            highlights: (events?.highlights ?? []).map { UserText($0) }, receiveLimit: LocalSearchStore.receiveLimit,
            continuation: events?.nextBatch.map { .more(ServerSearchBatch(token: $0)) } ?? .end)
    }
}

/// A damage sink that ignores reports.
struct IgnoredDamage: SearchDamageSink {
    /// Ignores the report.
    func damaged(_ target: SearchRebuildTarget) async {}
}

/// Why the scenario stopped.
enum SearchIntegrationError: Error {
    /// The only query was superseded.
    case superseded
    /// The pager stopped after a failure.
    case stopped
}

extension UserText {
    /// The text, for putting the test's own search term on the wire.
    var revealedForTest: String { revealForDisplay() }
}
