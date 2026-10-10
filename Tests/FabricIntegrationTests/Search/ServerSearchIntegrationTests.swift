import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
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
    /// endpoint, are merged: the six stored messages appear once each as `.both`, the six older ones as `.server`,
    /// the sticker as `.local`, nothing twice, newest message first.
    @Test func mergedLocalAndServerResultsLabelledAndDeduped() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "search-merge")) { instance in
            // Arrange
            let alice = try await instance.registerUser(prefix: "alice")
            let executor = try EndpointExecutor(instance: instance)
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
            let source = TuwunelServerSearch(executor: executor, account: alice)

            // Act
            guard case .page(let page) = try await session.firstPage(SearchQuery(text: UserText("budget review"), scope: .account, sequence: 1)) else {
                throw SearchIntegrationError.superseded
            }
            let eligible = try await local.readers.read { snapshot throws(StoreFailure) in
                try ServerSearchRooms.eligible(in: .account, snapshot: snapshot)
            }.value
            let pager = ServerSearchPager(source: source, term: UserText("budget review"), rooms: eligible)
            var serverResults: [ServerSearchResult] = []
            pagination: while true {
                switch await pager.next() {
                case .page(let results, _): serverResults += results
                case .end: break pagination
                case .failed(let failure): throw failure
                case .stoppedAfterFailure: throw SearchIntegrationError.stopped
                }
            }
            let merged = SearchMerge.merge(local: page.hits, server: serverResults, receiveLimit: LocalSearchStore.receiveLimit)
            await local.close()

            // Assert
            #expect(Set(page.hits.map(\.event)) == Set(sent.suffix(6) + [sticker]))
            #expect(eligible == [room])
            #expect(Set(serverResults.map(\.event)) == Set(sent))
            #expect(merged.count == 13)
            #expect(Set(merged.map(\.event)).count == 13)
            #expect(Set(merged.filter { $0.source == .both }.map(\.event)) == Set(sent.suffix(6)))
            #expect(Set(merged.filter { $0.source == .server }.map(\.event)) == Set(sent.prefix(6)))
            #expect(merged.filter { $0.source == .local }.map(\.event) == [sticker])
            #expect(merged.map(\.milliseconds) == merged.map(\.milliseconds).sorted(by: >))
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

/// A request-only `ServerSearchSource` over tuwunel through the generated `search` endpoint that records what each
/// request asked for and stores nothing, so this merge test runs over a store without DC's timeline; the account
/// runtime's `AccountServerSearch` (stored islands) is checked in `AccountServerSearchIntegrationTests`.
final class TuwunelServerSearch: ServerSearchSource {
    /// The executor.
    private let executor: EndpointExecutor
    /// The account.
    private let account: TestAccount
    /// The order, rooms and context limits of every request, as text.
    private let seen = Mutex<[[String: String]]>([])

    /// A source for `account`.
    init(executor: EndpointExecutor, account: TestAccount) {
        self.executor = executor
        self.account = account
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
        let results = (events?.results ?? []).compactMap { result -> ServerSearchResult? in
            guard case .valid(let event, _)? = result.result?.event else {
                return nil
            }
            return ServerSearchResult(event: event.eventId, room: event.room, originServerTimestamp: event.originServerTimestamp.milliseconds)
        }
        return ServerSearchPage(results: results, continuation: events?.nextBatch.map { .more(ServerSearchBatch(token: $0)) } ?? .end)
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
