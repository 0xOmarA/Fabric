import FabricAPI
import FabricCore
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The account runtime's server search (DC 7.5, 14.9) against tuwunel through the fault proxy: `AccountServerSearch`
/// over the real request coordinator, storing each page through `ServerSearchIslands` on a writer with DC's
/// projections and `SearchIndex`. The oracle is tuwunel's own history of the room.
@Suite(.serialized, .scratchDirectory)
struct AccountServerSearchIntegrationTests {
    /// Twenty "budget review" messages are on tuwunel, the oldest fifteen separated from the newest five by ten
    /// others; Alice's store holds the newest five after a sync with a gap above them. Searching the server pages
    /// through all twenty, each page within the inline index budget; the older results and their context are stored
    /// as an island with `Arrival.serverSearch` (their contexts overlap, the fillers keep them apart from main), every
    /// event once; opening the oldest result finds it placed in that island with no `/context` request; and the next
    /// local-only query finds all twenty.
    @Test func serverResultsStoredAsIndexedIslandsOpenWithoutRequest() async throws {
        try await ServerSearchFixture.with(suite: "search-adapter") { fixture in
            // Arrange
            let room = try await fixture.net.createRoom(name: "Budgets")
            var sent: [EventId] = []
            for index in 0..<15 {
                sent.append(try EventId(try await fixture.net.sendText("budget review \(index)", to: room)))
            }
            for index in 0..<10 {
                _ = try await fixture.net.sendText("filler \(index)", to: room)
            }
            for index in 15..<20 {
                sent.append(try EventId(try await fixture.net.sendText("budget review \(index)", to: room)))
            }
            try await fixture.syncer.sync(limit: 5)
            let before = try await fixture.localHits(of: "budget review")
            let eligible = try await fixture.readers.read { snapshot throws(StoreFailure) in
                try ServerSearchRooms.eligible(in: .account, snapshot: snapshot)
            }.value
            let pager = ServerSearchPager(source: fixture.source, term: UserText("budget review"), rooms: eligible)

            // Act
            var pages: [[ServerSearchResult]] = []
            pagination: while true {
                switch await pager.next() {
                case .page(let page, _): pages.append(page.results)
                case .end: break pagination
                case .failed(let failure): throw failure
                case .stoppedAfterFailure: throw SearchIntegrationError.stopped
                }
            }
            let oldest = try #require(sent.first)
            let opened = await fixture.focus.focus(on: oldest, in: room, trace: .random())
            let contextRequests = try await fixture.requests(containing: "/context/")
            let after = try await fixture.localHits(of: "budget review")
            let arrival = try await fixture.readers.read { snapshot throws(StoreFailure) in
                try snapshot.query(FirstArrivalQuery.ofEvent, oldest.rawValue).first
            }.value
            let order = try await fixture.storedOrder(of: room)

            // Assert
            #expect(Set(before) == Set(sent.suffix(5)))
            #expect(eligible.contains(room))
            #expect(Set(pages.flatMap { $0 }.map(\.event)) == Set(sent))
            #expect(pages.allSatisfy { $0.count <= ServerSearchRequest.resultLimit })
            guard case .placed(let placement) = opened else {
                Issue.record("not placed: \(opened)")
                return
            }
            #expect(placement.role == .island)
            #expect(contextRequests == 0)
            #expect(arrival == Arrival.serverSearch.rawValue)
            #expect(Set(after) == Set(sent))
            let stored = order.main.filter { $0.hasPrefix("$") } + order.islands.flatMap { $0 }.filter { $0.hasPrefix("$") }
            #expect(Set(stored).count == stored.count)
            #expect(Set(sent.map(\.rawValue)).isSubset(of: Set(stored)))
        }
    }
}

/// Alice's account store with DC's projections and `SearchIndex`, her sync applied by `SyncDriver`, and the runtime's
/// server search and `/context` loader over the real coordinator, which reaches tuwunel through the fault proxy.
struct ServerSearchFixture: Sendable {
    /// The server, proxy and coordinator.
    let net: NetFixture
    /// The writer.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// Alice's sync, applied to the store.
    let syncer: SyncDriver
    /// The island merge of server search pages.
    let islands: ServerSearchIslands
    /// The runtime's server search source.
    let source: AccountServerSearch
    /// The focused-view loader that opens a result.
    let focus: ContextLoader

    /// Runs `body` with a fresh server and store.
    static func with(suite: String, body: @Sendable (ServerSearchFixture) async throws -> Void) async throws {
        try await NetFixture.with(variant: InstanceVariant(suite: suite)) { net in
            let fixture = try await make(net: net)
            do {
                try await body(fixture)
            } catch {
                await fixture.writer.release()
                throw error
            }
            await fixture.writer.release()
        }
    }

    /// Builds the store and the parts.
    private static func make(net: NetFixture) async throws -> ServerSearchFixture {
        let store = StoreLocation(root: FabricPaths(root: try TestScratch.newFolder(named: "server-search")), account: net.account)
        let modules = try AccountSchema.dataCoreModuleSet()
        _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
        let secrets = EphemeralSecretStore()
        try secrets.provisionSealingKey(.sealingKey, seed: 11)
        let keys = secrets.sealingKeyProvider(for: .sealingKey)
        let lease = try await FileLeaseAcquirer(modules: modules, build: BuildIdentity.buildNumber).acquire(store, as: .app, wait: .immediate)
        let me = net.alice.userID
        let projections =
            HistoryFixture.projections(for: me) + [
                SearchIndex(ownUser: me, plaintext: DecryptedPayloadSearchSource(), clock: FixedSearchReceiveClock(LocalSearchStore.receiveLimit))
            ]
        ScenarioAudit.register(store: store, sealing: keys, projections: projections)
        let writer = try FencedWriter(store: store, lease: lease, registry: try ProjectionRegistry(projections), sealing: keys, feed: ChangeFeed())
        let readers = try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: keys)
        let settlement = FetchedEventSettlement(account: me, payloads: NoStoredPayloads())
        let time = IntegrationClock().timeSource
        let islands = ServerSearchIslands(writer: writer, settlement: settlement, time: time)
        return ServerSearchFixture(
            net: net, writer: writer, readers: readers,
            syncer: SyncDriver(net: net, writer: writer, quarantine: QuarantineWrite(account: me, anomalies: RoomAnomalies(kinds: IntentKindRegistry()))),
            islands: islands, source: AccountServerSearch(sender: net.coordinator, account: net.account, islands: islands),
            focus: ContextLoader(sender: net.coordinator, account: net.account, readers: readers, writer: writer, settlement: settlement, time: time))
    }

    /// The events a local-only query for `text` over the account finds on its first page.
    func localHits(of text: String) async throws -> [EventId] {
        let session = SearchSession(readers: readers, damage: IgnoredDamage())
        guard case .page(let page) = try await session.firstPage(SearchQuery(text: UserText(text), scope: .account, sequence: 1)) else {
            throw SearchIntegrationError.superseded
        }
        return page.hits.map(\.event)
    }

    /// Fabric's requests whose path contains `fragment`, as the proxy counted them.
    func requests(containing fragment: String) async throws -> Int {
        try await net.proxy.counters().requests.filter { ($0.key.removingPercentEncoding ?? $0.key).contains(fragment) }.values.reduce(0, +)
    }

    /// The event IDs of `room`'s main sequence and islands, in stored order.
    func storedOrder(of room: RoomId) async throws -> StoredOrder {
        StoredOrder(rows: try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(StoredItemsQuery.ofRoom, room.rawValue) }.value)
    }
}

/// Reads an event's first arrival code.
enum FirstArrivalQuery: StoreQuery {
    /// By event ID.
    case ofEvent

    /// The event ID text.
    typealias Bindings = String
    /// The `first_arrival` code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT e.first_arrival FROM event AS e JOIN event_ref AS r ON r.event_nid = e.event_nid WHERE r.event_id = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
