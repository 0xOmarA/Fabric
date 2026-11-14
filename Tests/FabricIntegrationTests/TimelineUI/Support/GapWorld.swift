import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestScratch
import FabricTestServer
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation

/// Alice's account store filled from a `ServerModel` (docs/TESTING.md 2, "Servers"), the server whose `/sync` caps each
/// room's timeline at `timelineLimit` events and marks it `limited`, leaving a gap with the response's `prev_batch`, and
/// whose `/messages` pages through the room from a token: the history of a room in which Bob, an `InProcessPeer`, wrote
/// every message. Alice's `/sync` is applied by `SyncDriver`; her pages go through the production pagination
/// controller, page exchange and merge over FabricNet's real coordinator (`MemoryTransport`). One manual clock runs the
/// server, the coordinator and the controller's retry instants; only a test moves it.
///
/// ```swift
/// let world = try await GapWorld.make(timelineLimit: 10)
/// try await world.bobSends(30, prefix: "old")
/// try await world.sync()                     // the 10 newest, with a gap above them
/// ```
struct GapWorld: Sendable {
    /// The clock of the server, the coordinator and the controller.
    let time: ManualTimeSource
    /// The server.
    let server: MemoryHomeserver
    /// Its accounts, rooms and history.
    let model: ServerModel
    /// Bob, who writes the room.
    let bob: InProcessPeer
    /// Alice's account on the server.
    let alice: ModelAccount
    /// The room Bob created and Alice joined.
    let room: RoomId
    /// Alice's account key.
    let account: AccountKey
    /// The store's writer.
    let writer: FencedWriter
    /// The store's readers.
    let readers: ReaderPool
    /// The change feed the timeline follows.
    let feed: ChangeFeed
    /// The production pagination controller.
    let controller: PaginationController
    /// Alice's `/sync`, applied to the store.
    let syncer: SyncDriver

    /// `GET /rooms/{roomId}/messages` of any room.
    static let messages = RequestPattern(.get, pathPrefix: "/_matrix/client/v3/rooms/")

    /// A fresh server whose `/sync` gives at most `timelineLimit` events of a room, with Bob's room joined by Alice, and
    /// Alice's empty store.
    static func make(timelineLimit: Int) async throws -> GapWorld {
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let model = ServerModel(server: server, timelineLimit: timelineLimit)
        let bob = try InProcessPeer(connection: server, account: try model.registerUser("bob"))
        let alice = try model.registerUser("alice")
        let room = try await bob.createRoom(inviting: [alice.userId], encrypted: false)
        try await InProcessPeer(connection: server, account: alice).join(room)
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: SingleAccount(account: account, homeserver: try HomeserverURL(validating: "https://example.org")),
                credentials: StaticToken(token: alice.accessToken), transport: MemoryTransport(servers: ["example.org": server]),
                time: time.timeSource, spill: .memoryOnly))
        let folder = try TestScratch.newFolder(named: "gap-world")
        let store = StoreLocation(root: FabricPaths(root: folder), account: account)
        let modules = try AccountSchema.dataCoreModuleSet()
        _ = try await StoreTemplates.createAccountStore(store, modules: modules, creator: .app)
        let secrets = EphemeralSecretStore()
        try secrets.provisionSealingKey(.sealingKey, seed: 7)
        let keys = secrets.sealingKeyProvider(for: .sealingKey)
        let lease = try await FileLeaseAcquirer(modules: modules, build: BuildIdentity.buildNumber).acquire(store, as: .app, wait: .immediate)
        let me = alice.userId
        let projections = HistoryFixture.projections(for: me)
        let feed = ChangeFeed()
        let writer = try FencedWriter(store: store, lease: lease, registry: try ProjectionRegistry(projections), sealing: keys, feed: feed)
        let readers = try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: keys)
        let settlement = FetchedEventSettlement(account: me, payloads: NoStoredPayloads())
        let anomalies = RoomAnomalies(kinds: IntentKindRegistry())
        let clock = time.timeSource
        let exchange = PageExchange(sender: coordinator, account: account, writer: writer, settlement: settlement, anomalies: anomalies, time: clock)
        let controller = PaginationController(
            exchange: exchange, readers: readers,
            focus: ContextLoader(sender: coordinator, account: account, readers: readers, writer: writer, settlement: settlement, time: clock),
            threads: ThreadLoader(sender: coordinator, account: account, readers: readers, writer: writer, settlement: settlement, time: clock))
        let token = alice.accessToken
        let syncer = SyncDriver(
            me: me, time: clock, writer: writer, quarantine: QuarantineWrite(account: me, anomalies: anomalies),
            fetch: { query in
                let request = ServerRequest(
                    .get, "/_matrix/client/v3/sync", query: query.sorted { $0.key < $1.key }.map { QueryItem(name: $0.key, value: $0.value) },
                    caller: .bearer(token))
                guard case .answered(let answer) = await server.exchange(request), (200..<300).contains(answer.status) else {
                    throw GapWorldFailure.syncRefused
                }
                return try JSONDocument.parse(answer.body)
            })
        return GapWorld(
            time: time, server: server, model: model, bob: bob, alice: alice, room: room, account: account, writer: writer, readers: readers,
            feed: feed, controller: controller, syncer: syncer)
    }

    /// Bob sends `count` messages "`prefix` 01", "`prefix` 02", … in order; returns their IDs.
    @discardableResult
    func bobSends(_ count: Int, prefix: String) async throws -> [EventId] {
        var sent: [EventId] = []
        for index in 1...count {
            sent.append(try await bob.send(text: "\(prefix) \(index < 10 ? "0" : "")\(index)", in: room))
        }
        return sent
    }

    /// One `/sync` of Alice, applied.
    func sync() async throws {
        try await syncer.sync(limit: 1_000)
    }

    /// The body of Alice's `/messages` page of the room's `limit` newest events, as the server answers it.
    func newestPage(limit: Int) async throws -> [UInt8] {
        let request = ServerRequest(
            .get, "/_matrix/client/v3/rooms/\(room.rawValue)/messages", query: [QueryItem(name: "dir", value: "b"), QueryItem(name: "limit", value: "\(limit)")],
            caller: .bearer(alice.accessToken))
        guard case .answered(let answer) = await server.exchange(request), (200..<300).contains(answer.status) else {
            throw GapWorldFailure.syncRefused
        }
        return answer.body
    }

    /// The `/messages` requests the server received.
    var pageRequests: Int {
        server.count(matching: Self.messages)
    }

    /// Every message of the room in the server's order, oldest first.
    var serverMessages: [String] {
        model.timeline(of: room).filter { $0.type == "m.room.message" }.map(\.eventId)
    }

    /// Releases the store.
    func close() async {
        await writer.release()
    }
}

/// Why a world could not be read.
enum GapWorldFailure: Error {
    /// The server refused Alice's `/sync`.
    case syncRefused
}
