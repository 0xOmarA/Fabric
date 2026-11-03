import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricRichText
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratch
import FabricWork
import Foundation
import Synchronization

/// Room history against tuwunel (DC 6.9, 7.4, 7.5, 8.8): Alice's account store with DC's projections, her
/// sync responses applied by `SyncDriver`, and W5.2's parts wired as the owner wires them over the real
/// coordinator, which reaches tuwunel through the fault proxy. Bob is a nio peer who writes the room's history;
/// Alice's second device, also nio, reads it. PN's work rows are faked with PN's rules (`IntegrationGapWork`).
struct HistoryFixture: Sendable {
    /// The server, proxy and coordinator.
    let net: NetFixture
    /// Bob's nio peer.
    let bob: NioPeer
    /// Alice's second device, a nio peer.
    let aliceElsewhere: NioPeer
    /// The account store.
    let store: StoreLocation
    /// The writer.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// The change feed.
    let feed: ChangeFeed
    /// The registered intent kinds.
    let kinds: IntentKindRegistry
    /// The anomaly reporter.
    let anomalies: RoomAnomalies
    /// The pagination controller.
    let controller: PaginationController
    /// The loader of events by ID.
    let loader: EventLoader
    /// PN's work rows, faked.
    let work: IntegrationGapWork
    /// Alice's sync, applied to the store.
    let syncer: SyncDriver
    /// The process clock of the exchange, the loaders and the controller's retry instants.
    let clock: IntegrationClock
    /// The clocks every component of the fixture is given, over `clock`.
    let time: TimeSource
    /// DC's projections, as registered on the writer.
    let projections: [any Projection]

    /// Runs `body` with a fresh server, peers and store, the proxy showing the server to Fabric as `face`.
    static func with(face: ServerFace = .asIs, body: @Sendable (HistoryFixture) async throws -> Void) async throws {
        try await NetFixture.with(face: face) { net in
            let bobAccount = try await net.server.registerUser(prefix: "bob")
            let bob = try await NioPeer.start(account: bobAccount, homeserver: net.server.serverURL)
            let elsewhere: NioPeer
            do {
                elsewhere = try await NioPeer.start(account: try await secondDevice(of: net), homeserver: net.server.serverURL)
            } catch {
                await bob.stop()
                throw error
            }
            do {
                try await body(try await make(net: net, bob: bob, elsewhere: elsewhere))
            } catch {
                await bob.stop()
                await elsewhere.stop()
                throw error
            }
            await bob.stop()
            await elsewhere.stop()
        }
    }

    /// Builds the store and the parts.
    private static func make(net: NetFixture, bob: NioPeer, elsewhere: NioPeer) async throws -> HistoryFixture {
        let folder = try TestScratch.newFolder(named: "history")
        let store = StoreLocation(root: FabricPaths(root: folder), account: net.account)
        let modules = try AccountSchema.dataCoreModuleSet()
        _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
        let secrets = EphemeralSecretStore()
        try secrets.provisionSealingKey(.sealingKey, seed: 7)
        let keys = secrets.sealingKeyProvider(for: .sealingKey)
        let lease = try await FileLeaseAcquirer(modules: modules, build: BuildIdentity.buildNumber).acquire(store, as: .app, wait: .immediate)
        let me = net.alice.userID
        let projections = Self.projections(for: me)
        let feed = ChangeFeed()
        ScenarioAudit.register(store: store, sealing: keys, projections: projections)
        let writer = try FencedWriter(store: store, lease: lease, registry: try ProjectionRegistry(projections), sealing: keys, feed: feed)
        let readers = try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: keys)
        let settlement = FetchedEventSettlement(account: me, payloads: NoStoredPayloads())
        let steps = StateSnapshotSteps(sender: net.coordinator, account: net.account, readers: readers, paths: store.paths, ingest: RoomStateIngest(account: me))
        var kinds = IntentKindRegistry()
        try kinds.register(RepairRoomKind(steps: steps, account: me, projections: projections))
        try kinds.register(RefreshRoomStateKind(steps: steps))
        let anomalies = RoomAnomalies(kinds: kinds)
        let clock = IntegrationClock()
        let time = clock.timeSource
        let exchange = PageExchange(
            sender: net.coordinator, account: net.account, writer: writer, settlement: settlement, anomalies: anomalies, time: time)
        let work = IntegrationGapWork()
        try kinds.register(NotificationGapFillKind(exchange: exchange, readers: readers, work: work, throttle: GapFillThrottle()))
        let focus = ContextLoader(sender: net.coordinator, account: net.account, readers: readers, writer: writer, settlement: settlement, time: time)
        return HistoryFixture(
            net: net, bob: bob, aliceElsewhere: elsewhere, store: store, writer: writer, readers: readers, feed: feed, kinds: kinds,
            anomalies: anomalies,
            controller: PaginationController(
                exchange: exchange, readers: readers, focus: focus,
                threads: ThreadLoader(sender: net.coordinator, account: net.account, readers: readers, writer: writer, settlement: settlement, time: time)),
            loader: EventLoader(sender: net.coordinator, account: net.account, readers: readers, writer: writer, settlement: settlement, time: time),
            work: work, syncer: SyncDriver(net: net, writer: writer, quarantine: QuarantineWrite(account: me, anomalies: anomalies)), clock: clock,
            time: time, projections: projections)
    }

    /// DC's projections, as the runtime registers them.
    static func projections(for me: UserId) -> [any Projection] {
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "spoiler, hidden", quote: "quote", codeBlock: "code block", listItem: "list item")
        return [
            RelationsIndex(ownUser: me, plaintext: NoDecryptedPayloads()),
            RoomSummary(ownUser: me, plaintext: NoDecryptedPayloads(), previewWords: words),
            UnreadCounts(account: me, plaintext: NoDecryptedPayloads()), RoomListOrder(), SpaceGraph(),
        ]
    }

    /// Alice's user ID.
    var alice: UserId { net.alice.userID }

    /// A room Alice created, which Bob joined.
    func sharedRoom(name: String) async throws -> RoomId {
        let room = try await net.createRoom(name: name)
        _ = try await net.server.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(room.rawValue)/invite", body: ["user_id": .string(bob.account.userID.rawValue)]),
            as: net.alice
        ).requiring(status: 200..<300, path: "invite")
        try await bob.join(room)
        return room
    }

    /// Bob sends `count` messages `<prefix> 0` to `<prefix> count-1`; returns their IDs in send order.
    @discardableResult
    func bobSends(_ count: Int, prefix: String, in room: RoomId) async throws -> [EventId] {
        var sent: [EventId] = []
        for index in 0..<count {
            sent.append(try await bob.sendText("\(prefix) \(index)", to: room))
        }
        return sent
    }

    /// Every event of `room` in the server's order, oldest first, paged with `/messages` as Alice.
    func serverOrder(of room: RoomId) async throws -> [String] {
        var collected: [String] = []
        var from: String?
        repeat {
            var query = ["dir": "b", "limit": "100"]
            if let from {
                query["from"] = from
            }
            let response = try await net.server.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/messages", query: query), as: net.alice
            ).requiring(status: 200..<300, path: "messages")
            let root = try response.document().root
            collected += try root.member("chunk").elements().map { try $0.decode(String.self, at: "event_id") }
            from = try root.decodeIfPresent(String.self, at: "end")
        } while from != nil
        return collected.reversed()
    }

    /// The event IDs of `room`'s main sequence and islands, in stored order, with gaps and boundaries, without the
    /// malformed items the fixture's face spliced in.
    func storedOrder(of room: RoomId) async throws -> StoredOrder {
        let rows = try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(StoredItemsQuery.ofRoom, room.rawValue) }.value
        return StoredOrder(rows: rows, face: net.face)
    }

    /// Runs an intent engine until `intent` settles, then stops it.
    func run(_ intent: IntentID) async -> IntentOutcome {
        let engine = IntentEngine(writer: writer, readers: readers, feed: feed, kinds: kinds, conditions: AlwaysOnline(), time: .system, jitter: .none)
        let task = Task { try await engine.run() }
        let outcome = await engine.handle(for: intent).outcome()
        task.cancel()
        _ = await task.result
        return outcome
    }

    /// Creates a notification gap fill of `gap` and assigns it in the fake work rows.
    func createGapFill(_ gap: GapID, in room: RoomId) async throws -> IntentID {
        let fills = NotificationGapFills(kinds: kinds)
        let intent = try await write { txn throws(StoreFailure) in try fills.create(room: room, gap: gap, priority: .other, trace: .random(), in: &txn) }
        work.assign(intent, to: gap)
        return intent
    }

    /// Runs `body` in one fenced write.
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        let now = ContinuousClock.now
        return try await writer.write(.commandImport(.random()), context: CommitContext(attention: .none, now: now, receivedAt: now), body).value
    }

    /// Runs `body` on a reader snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }

    /// Fabric's requests whose path starts with `prefix`, as the proxy counted them.
    func fabricRequests(startingWith prefix: String) async throws -> Int {
        try await net.proxy.counters().requests.filter { ($0.key.removingPercentEncoding ?? $0.key).contains(prefix) }.values.reduce(0, +)
    }

    /// Logs Alice in on a second device with her password.
    private static func secondDevice(of net: NetFixture) async throws -> TestAccount {
        let body: JSONValue = [
            "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(net.alice.userID.rawValue)],
            "password": .string(net.alice.password), "initial_device_display_name": "nio",
        ]
        let root = try await net.server.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/login", body: body), as: nil)
            .requiring(status: 200..<300, path: "login").document().root
        return TestAccount(
            userID: net.alice.userID, deviceID: try DeviceId(try root.decode(String.self, at: "device_id")),
            accessToken: try root.decode(String.self, at: "access_token"), password: net.alice.password)
    }
}

/// A room's stored order.
struct StoredOrder: Sendable, Equatable {
    /// Main's items, oldest first: event IDs, `gap:<cause>` and `boundary:<code>`.
    let main: [String]
    /// Each island's items.
    let islands: [[String]]

    /// The order from its rows, without the malformed items `face` splices into every timeline (`ServerFace.hostile`),
    /// which Fabric keeps inert where they first arrived and the server never had.
    init(rows: [StoredItemRow], face: ServerFace = .asIs) {
        var main: [String] = []
        var islands: [Int64: [String]] = [:]
        let spliced = face.splicedEventIDs
        for row in rows where !spliced.contains(row.text) {
            switch row.role {
            case .main: main.append(row.text)
            case .island: islands[row.sequence, default: []].append(row.text)
            }
        }
        self.main = main
        self.islands = islands.keys.sorted().compactMap { islands[$0] }
    }

    /// Main's event IDs only.
    var mainEvents: [String] {
        main.filter { $0.hasPrefix("$") }
    }

    /// Main's gaps.
    var mainGaps: [String] {
        main.filter { $0.hasPrefix("gap:") }
    }

    /// Main's gaps after its first event: the ones that separate stored events, leaving out the gap above
    /// the oldest stored event that an initial sync leaves when its timeline does not say it reached the
    /// room's start.
    var interiorGaps: [String] {
        main.drop { !$0.hasPrefix("$") }.filter { $0.hasPrefix("gap:") }
    }

    /// Main's boundaries.
    var mainBoundaries: [String] {
        main.filter { $0.hasPrefix("boundary:") }
    }
}

/// One stored item.
struct StoredItemRow: Sendable, SQLRowDecodable {
    /// Its sequence.
    let sequence: Int64
    /// The sequence's role.
    let role: SequenceRole
    /// The event ID, `gap:<id>:<cause>` or `boundary:<code>`.
    let text: String

    /// Decodes `sequence_id, role, kind, event_id, gap_id, cause, boundary`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        sequence = try row.int64(0)
        role = try row.code(SequenceRole.self, 1)
        switch try row.code(ItemKind.self, 2) {
        case .event: text = try row.text(3)
        case .gap: text = "gap:\(try row.int64(4)):\(try row.int64(5))"
        case .boundary: text = "boundary:\(try row.int64(6))"
        }
    }
}

/// Reads a room's items.
enum StoredItemsQuery: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// One item.
    typealias Row = StoredItemRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT ts.sequence_id, ts.role, ti.kind, er.event_id, ti.gap_id, g.cause, ti.boundary
        FROM timeline_sequence AS ts
        JOIN timeline_item AS ti ON ti.sequence_id = ts.sequence_id
        LEFT JOIN event_ref AS er ON er.event_nid = ti.event_nid
        LEFT JOIN timeline_gap AS g ON g.gap_id = ti.gap_id
        WHERE ts.room_nid = (SELECT room_nid FROM room_ref WHERE room_id = ?1)
        ORDER BY ts.role, ts.sequence_id, ti.order_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// PN's `notify_gap_work`, faked with PN's rules: a row names a gap until the gap is closed or `unavailable`.
final class IntegrationGapWork: GapFillWorkSource {
    /// The rows, oldest first.
    private let rows = Mutex<[IntegrationWorkRow]>([])

    /// No rows.
    init() {}

    /// Inserts the row of `intent`.
    func assign(_ intent: IntentID, to gap: GapID) {
        rows.withLock { $0.append(IntegrationWorkRow(intent: intent, gap: gap)) }
    }

    /// The row of `intent`, ended when its gap is gone or `unavailable`.
    func assignment(for intent: IntentID, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> GapFillAssignment {
        guard let gap = rows.withLock({ $0.first { $0.intent == intent }?.gap }), let fill = try snapshot.query(GapFillCodeQuery.byID, gap.value).first,
            fill != GapFill.unavailable.rawValue
        else {
            return .ended
        }
        return .assigned(gap: gap, priority: .other)
    }

    /// Every row has priority `other`, so the oldest work first.
    func fillOrder(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [IntentID] {
        rows.withLock { $0.map(\.intent) }
    }
}

/// One fake work row.
private struct IntegrationWorkRow: Sendable {
    /// The intent that fills it.
    let intent: IntentID
    /// The gap.
    let gap: GapID
}

/// Reads a gap's fill code.
enum GapFillCodeQuery: StoreQuery {
    /// By ID.
    case byID

    /// The gap.
    typealias Bindings = Int64
    /// The code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT fill FROM timeline_gap WHERE gap_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A continuous clock the test moves by hand, whose instants are `ContinuousClock` instants starting at the real
/// current instant, so every component given its `timeSource` shares one timeline.
final class IntegrationClock: ContinuousInstantClock, Sendable {
    /// The current reading.
    private let reading = Mutex(ContinuousClock.now)

    /// A clock at the real current instant.
    init() {}

    /// The current reading.
    var now: ContinuousClock.Instant {
        reading.withLock { $0 }
    }

    /// The current reading, which is already a `ContinuousClock` instant.
    var continuousInstant: ContinuousClock.Instant {
        now
    }

    /// One nanosecond.
    var minimumResolution: Duration { .nanoseconds(1) }

    /// Nothing the fixture runs sleeps on this clock (retries are instants compared with `now`), so a sleep is refused
    /// as a cancellation rather than waited for in real time.
    func sleep(until deadline: ContinuousClock.Instant, tolerance: Duration?) async throws {
        throw CancellationError()
    }

    /// Both clocks of a time source are this clock.
    var timeSource: TimeSource {
        TimeSource(continuous: self, suspending: self, activity: .untracked)
    }

    /// Moves the reading forward.
    func advance(by duration: Duration) {
        reading.withLock { $0 += duration }
    }
}
