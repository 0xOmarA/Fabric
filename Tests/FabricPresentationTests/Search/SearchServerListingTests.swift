import FabricCore
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Synchronization
import Testing

/// What the search field lists after "search older messages on the server" (DC 14.9; SEARCH-08; CR-W6-14, CR-W6-15),
/// through the production `ServerSearchSession` over DC's real index, with a scripted source that stores each page's
/// messages as the account runtime's islands do: every server result is listed by event ID, including the ones the
/// local query cannot match, the server's hits stay with the query's results, and the offer follows the rooms the
/// request's filter would name.
///
/// No wait has a clock or a time limit: each waits for the model's own observation callbacks (`untilChanged`).
@MainActor
@Suite(.scratchDirectory)
struct SearchServerListingTests {
    /// The search pane's room.
    static let room = try! RoomId("!listing:example.org")

    /// Searching "plans" finds nothing locally; the server returns "planning session" with the highlight "planning",
    /// matched by its own stemming. After the server page the result is listed, labelled as the server's, emphasising
    /// the server's word.
    @Test func serverResultTheLocalIndexCannotMatchIsListed() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Listing", members: [PresentationStore.alice])
        _ = try await store.syncLimited([TestMessage("$recent", in: Self.room, body: "recent note", at: 1_700_000_200_000)], prevBatch: "earlier")
        let planning = TestMessage("$planning", in: Self.room, body: "planning session", at: 1_700_000_100_000)
        let source = StoringServerSearch(store: store, pages: [StoredPage(storing: [planning], highlights: ["planning"], next: nil)])
        let search = SearchModel(
            session: SearchSession(readers: store.readers, damage: IgnoredDamage()),
            server: .available(ServerSearchSession(readers: store.readers, source: source, plaintext: DecryptedPayloadSearchSource())))
        search.query("plans", scope: .account)
        await untilChanged({ search.serverProgress }, from: nil)
        let offered = search.serverProgress
        let localOnly = search.resultEvents

        // Act
        search.searchServer()
        await untilChanged({ search.serverProgress }, from: .searching)

        // Assert
        #expect(offered == .offered)
        #expect(localOnly.isEmpty)
        #expect(search.resultEvents == [try EventId("$planning")])
        #expect(search.resultSources == [.server])
        #expect(search.resultEmphasis == [.serverHighlights([UserText("planning")])])
        #expect(source.requestedRooms == [[Self.room]])
        await store.release()
    }

    /// A full page of nine results none of which the local post-filter matches lists all nine; the server's second
    /// page appends nine more, so nothing a page took a slot for is lost.
    @Test func fullPageOfUnmatchableServerResultsLosesNone() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Listing", members: [PresentationStore.alice])
        _ = try await store.syncLimited([TestMessage("$recent", in: Self.room, body: "recent note", at: 1_700_000_900_000)], prevBatch: "earlier")
        let first = (0..<9).map { TestMessage("$a\($0)", in: Self.room, body: "planning round \($0)", at: 1_700_000_800_000 - Int64($0)) }
        let second = (0..<9).map { TestMessage("$b\($0)", in: Self.room, body: "planning stage \($0)", at: 1_700_000_700_000 - Int64($0)) }
        let source = StoringServerSearch(
            store: store,
            pages: [StoredPage(storing: first, highlights: ["planning"], next: "page-2"), StoredPage(storing: second, highlights: ["planning"], next: nil)])
        let search = SearchModel(
            session: SearchSession(readers: store.readers, damage: IgnoredDamage()),
            server: .available(ServerSearchSession(readers: store.readers, source: source, plaintext: DecryptedPayloadSearchSource())))
        search.query("plans", scope: .account)
        await untilChanged({ search.serverProgress }, from: nil)

        // Act
        search.searchServer()
        await untilChanged({ search.serverProgress }, from: .searching)
        let afterFirst = search.resultEvents
        let progressAfterFirst = search.serverProgress
        search.searchServer()
        await untilChanged({ search.serverProgress }, from: .searching)

        // Assert
        #expect(afterFirst == (try first.map { try EventId($0.id) }))
        #expect(progressAfterFirst == .more)
        #expect(search.resultEvents == (try (first + second).map { try EventId($0.id) }))
        #expect(search.resultSources == Array(repeating: .server, count: 18))
        #expect(search.serverProgress == .finished)
        await store.release()
    }

    /// After a server page, loading the next local page (the last one) keeps the server-only hit beside the local ones.
    @Test func serverOnlyHitsSurviveLoadMore() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Listing", members: [PresentationStore.alice])
        let local = (0..<31).map { TestMessage("$l\($0)", in: Self.room, body: "plans \($0)", at: 1_700_000_500_000 + Int64($0)) }
        _ = try await store.syncLimited(local, prevBatch: "earlier")
        let planning = TestMessage("$planning", in: Self.room, body: "planning session", at: 1_700_000_100_000)
        let source = StoringServerSearch(store: store, pages: [StoredPage(storing: [planning], highlights: ["planning"], next: nil)])
        let search = SearchModel(
            session: SearchSession(readers: store.readers, damage: IgnoredDamage()),
            server: .available(ServerSearchSession(readers: store.readers, source: source, plaintext: DecryptedPayloadSearchSource())))
        search.query("plans", scope: .account)
        await untilChanged({ search.serverProgress }, from: nil)
        search.searchServer()
        await untilChanged({ search.serverProgress }, from: .searching)
        let afterServer = search.resultEvents

        // Act
        search.loadMore()
        await untilChanged({ search.hasMoreLocalResults }, from: true)

        // Assert
        #expect(afterServer.count == 31)
        #expect(afterServer.last == (try EventId("$planning")))
        #expect(search.resultEvents.count == 32)
        #expect(search.resultEvents.last == (try EventId("$planning")))
        #expect(Set(search.resultEvents) == Set(try (local + [planning]).map { try EventId($0.id) }))
        await store.release()
    }

    /// The offer follows the rooms the request's filter would name: an unencrypted room with gaps offers the server
    /// search, an encrypted room with gaps alone never does (the server does not search it; the coverage note says it
    /// is searched on this Mac only), and a scope holding both offers it and names only the unencrypted room.
    @Test(arguments: OfferCase.allCases)
    func offerRequiresAServerSearchableRoomWithGaps(_ offerCase: OfferCase) async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let open = try RoomId("!open:example.org")
        let sealed = try RoomId("!sealed:example.org")
        if offerCase.joinsOpenRoom {
            try await store.join(open, name: "Open", members: [PresentationStore.alice])
            _ = try await store.syncLimited([TestMessage("$open", in: open, body: "budget open", at: 1_700_000_200_000)], prevBatch: "earlier-open")
        }
        if offerCase.joinsSealedRoom {
            try await store.joinEncrypted(sealed, name: "Sealed", members: [PresentationStore.alice])
            _ = try await store.syncLimited([TestMessage("$sealed", in: sealed, body: "budget sealed", at: 1_700_000_100_000)], prevBatch: "earlier-sealed")
        }
        let source = StoringServerSearch(store: store, pages: [StoredPage(storing: [], highlights: [], next: nil)])
        let search = SearchModel(
            session: SearchSession(readers: store.readers, damage: IgnoredDamage()),
            server: .available(ServerSearchSession(readers: store.readers, source: source, plaintext: DecryptedPayloadSearchSource())))

        // Act
        search.query("budget", scope: .account)
        await untilChanged({ search.serverProgress }, from: nil)
        let offer = search.serverProgress
        search.searchServer()
        if offer == .offered {
            await untilChanged({ search.serverProgress }, from: .searching)
        }

        // Assert
        #expect(offer == offerCase.expectedOffer)
        #expect(source.requestedRooms == (offerCase.expectedOffer == .offered ? [[open]] : []))
        await store.release()
    }
}

/// One combination of rooms with gaps a search covers.
enum OfferCase: CaseIterable, Sendable {
    /// One unencrypted room.
    case unencryptedRoom
    /// One encrypted room.
    case encryptedRoom
    /// One of each.
    case bothRooms

    /// Whether the unencrypted room is joined.
    var joinsOpenRoom: Bool { self != .encryptedRoom }
    /// Whether the encrypted room is joined.
    var joinsSealedRoom: Bool { self != .unencryptedRoom }
    /// What the results offer.
    var expectedOffer: ServerSearchProgress { self == .encryptedRoom ? .notOffered : .offered }
}

extension SearchModel {
    /// Whether the shown results have another local page.
    var hasMoreLocalResults: Bool {
        guard case .results(let results) = state, case .more = results.continuation else {
            return false
        }
        return true
    }

    /// What each shown hit emphasises.
    var resultEmphasis: [SearchEmphasis] {
        if case .results(let results) = state { results.hits.map(\.emphasis) } else { [] }
    }
}

extension PresentationStore {
    /// Joins `room` as `join` does, its state also holding `m.room.encryption`, so DC records it encrypted.
    func joinEncrypted(_ room: RoomId, name: String, members: [UserId]) async throws {
        let local = String(room.rawValue.dropFirst().prefix { $0 != ":" })
        var state = [
            try Self.event(#"{"event_id":"$\#(local)-create","type":"m.room.create","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000000,"content":{"room_version":"11"}}"#, in: room),
            try Self.event(#"{"event_id":"$\#(local)-name","type":"m.room.name","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000000,"content":{"name":"\#(name)"}}"#, in: room),
            try Self.event(#"{"event_id":"$\#(local)-encryption","type":"m.room.encryption","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000000,"content":{"algorithm":"m.megolm.v1.aes-sha2"}}"#, in: room),
        ]
        for (index, user) in ([Self.me] + members).enumerated() {
            state.append(
                try Self.event(
                    #"{"event_id":"$\#(local)-member\#(index)","type":"m.room.member","state_key":"\#(user.rawValue)","sender":"\#(user.rawValue)","origin_server_ts":1700000000000,"content":{"membership":"join"}}"#,
                    in: room))
        }
        let delta = RoomDelta(
            room: room, section: .join,
            state: .after(StateBlock(events: state), scope: .complete(types: StateTypeSelection(types: .all, members: .complete))),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        let ingest = RoomStateIngest(account: Self.me)
        try await write { txn throws(StoreFailure) in
            _ = try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }
}

/// One page a `StoringServerSearch` answers.
struct StoredPage: Sendable {
    /// The messages the page stores and returns as its results, newest first.
    let storing: [TestMessage]
    /// The page's `highlights`.
    let highlights: [String]
    /// The `next_batch` the page carries, nil on the last page.
    let next: String?
}

/// A server search over fixed pages; each page's messages are stored, then returned as its results, as the account
/// runtime's islands store a page before it answers.
final class StoringServerSearch: ServerSearchSource {
    /// The store a page is written to.
    private let store: PresentationStore
    /// The pages still to answer.
    private let pages: Mutex<[StoredPage]>
    /// The rooms of every request, in order.
    private let rooms = Mutex<[[RoomId]]>([])

    /// A source answering `pages` over `store`.
    init(store: PresentationStore, pages: [StoredPage]) {
        self.store = store
        self.pages = Mutex(pages)
    }

    /// The filter rooms of each request so far.
    var requestedRooms: [[RoomId]] { rooms.withLock { $0 } }

    /// Stores and returns the next page; a request past the last page fails.
    func search(_ request: ServerSearchRequest) async throws(ServerSearchFailure) -> ServerSearchPage {
        rooms.withLock { $0.append(request.rooms) }
        guard let page = pages.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) else {
            throw .failed(.localFault)
        }
        do {
            if !page.storing.isEmpty {
                _ = try await store.sync(page.storing)
            }
            return ServerSearchPage(
                results: try page.storing.map { ServerSearchResult(event: try EventId($0.id), room: $0.room, originServerTimestamp: $0.timestamp) },
                highlights: page.highlights.map(UserText.init), receiveLimit: ServerInstant(milliseconds: 1_800_000_000_000),
                continuation: page.next.map { .more(ServerSearchBatch(token: $0)) } ?? .end)
        } catch {
            throw .failed(.storageTransient)
        }
    }
}
