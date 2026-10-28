import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricWork
import Foundation
import Synchronization

/// An account store with DC's modules, a scripted homeserver of one room, and the pagination and repair parts
/// of W5.2 wired as the owner wires them: the page exchange, the controller, and the intent kinds
/// `sync.notificationGapFill`, `sync.repairRoom` and `sync.refreshRoomState` registered for an intent engine
/// the test runs.
struct PaginationFixture {
    /// The account.
    static let me = try! UserId("@me:server.example")

    /// The store.
    let schema: SchemaFixture
    /// The writer, with `projections` registered.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// The change feed the engine follows.
    let feed: ChangeFeed
    /// The homeserver.
    let server: ScriptedHomeserver
    /// The room's script.
    let room: ServerRoom
    /// The registered intent kinds.
    let kinds: IntentKindRegistry
    /// The page exchange.
    let exchange: PageExchange
    /// The controller.
    let controller: PaginationController
    /// PN's work rows, faked.
    let work: FakeGapWork
    /// The anomaly reporter.
    let anomalies: RoomAnomalies
    /// The projections, in registration order.
    let projections: [any Projection]
    /// The process clock of the exchange, the loaders and the controller's retry instants.
    let clock: ManualClock
    /// The clocks every component of the fixture is given, over `clock`.
    let time: TimeSource
    /// The registered gap-fill kind, for tests that run its step by hand.
    let gapFill: NotificationGapFillKind
    /// The registered repair kind, for tests that run its steps by hand.
    let repair: RepairRoomKind

    /// A fresh store whose room is `room`, with `projections` registered and the fetched events' payloads handled
    /// by `payloads` (none stored unless given).
    static func make(
        _ room: ServerRoom, projections: [any Projection] = [], payloads: any FetchedEventPayloads = NoStoredPayloads()
    ) async throws -> PaginationFixture {
        let schema = try SchemaFixture.fresh()
        let lease = try await FileLeaseAcquirer(modules: schema.modules, build: BuildIdentity.buildNumber).acquire(schema.store, as: .app, wait: .immediate)
        let feed = ChangeFeed()
        let writer = try FencedWriter(
            store: schema.store, lease: lease, registry: try ProjectionRegistry(projections), sealing: schema.keys, feed: feed)
        let readers = try schema.readers()
        let server = ScriptedHomeserver(room)
        let settlement = FetchedEventSettlement(account: me, payloads: payloads)
        let steps = StateSnapshotSteps(
            sender: server, account: schema.store.account, readers: readers, paths: schema.store.paths, ingest: RoomStateIngest(account: me))
        var kinds = IntentKindRegistry()
        let repair = RepairRoomKind(steps: steps, account: me, projections: projections)
        try kinds.register(repair)
        try kinds.register(RefreshRoomStateKind(steps: steps))
        let anomalies = RoomAnomalies(kinds: kinds)
        let clock = ManualClock()
        let time = clock.timeSource
        let exchange = PageExchange(
            sender: server, account: schema.store.account, writer: writer, settlement: settlement, anomalies: anomalies, time: time)
        let work = FakeGapWork()
        let gapFill = NotificationGapFillKind(exchange: exchange, readers: readers, work: work, throttle: GapFillThrottle())
        try kinds.register(gapFill)
        let focus = ContextLoader(sender: server, account: schema.store.account, readers: readers, writer: writer, settlement: settlement, time: time)
        return PaginationFixture(
            schema: schema, writer: writer, readers: readers, feed: feed, server: server, room: room, kinds: kinds, exchange: exchange,
            controller: PaginationController(
                exchange: exchange, readers: readers, focus: focus,
                threads: ThreadLoader(sender: server, account: schema.store.account, readers: readers, writer: writer, settlement: settlement, time: time)),
            work: work,
            anomalies: anomalies, projections: projections, clock: clock, time: time, gapFill: gapFill, repair: repair)
    }

    /// Runs `body` in one fenced write.
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await SchemaFixture.write(writer, body)
    }

    /// Runs `body` on a reader snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }

    /// Creates the room's `room_meta` row.
    func createRoom() async throws {
        let room = self.room.room
        try await write { txn throws(StoreFailure) in try TimelineFixture.createRoom(room, &txn) }
    }

    /// Applies a sync response at the live end.
    @discardableResult
    func applySync(_ response: SyncResponse) async throws -> MergeReport {
        try await write { txn throws(StoreFailure) in try TimelineFixture.applySync(response, &txn) }
    }

    /// The room's shape now.
    func shape() async throws -> StoredShape {
        let room = self.room
        return try await write { txn throws(StoreFailure) in try ShapeReader.read(room.room, tag: room.tag, txn) }
    }

    /// Creates a notification gap fill of `gap` and assigns it in the fake work rows.
    func createGapFill(_ gap: GapID, priority: GapPriority = .other) async throws -> IntentID {
        let fills = NotificationGapFills(kinds: kinds)
        let room = self.room.room
        let intent = try await write { txn throws(StoreFailure) in try fills.create(room: room, gap: gap, priority: priority, trace: .random(), in: &txn) }
        work.assign(intent, to: gap, priority: priority)
        return intent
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

    /// The gap row's fill code and attempts, or `nil` when the gap is gone.
    func fill(of gap: GapID) async throws -> GapFillRow? {
        try await read { snapshot throws(StoreFailure) in try snapshot.query(GapFillProbe.byID, gap.value).first }
    }
}

/// A continuous clock the test moves by hand, whose instants are `ContinuousClock` instants starting at the real
/// current instant, so every component given its `timeSource` shares one timeline.
final class ManualClock: ContinuousInstantClock, Sendable {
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
        TimeSource(continuous: self, suspending: self)
    }

    /// Moves the reading forward.
    func advance(by duration: Duration) {
        reading.withLock { $0 += duration }
    }
}

/// PN's `notify_gap_work`, faked with PN's rules: a row names a gap until the gap is closed or `unavailable`,
/// when PN deletes it (PN 1.7.7 step 4), coalescing re-points it (step 5), and the rows' fill order is the most
/// urgent priority first, then the oldest row.
final class FakeGapWork: GapFillWorkSource {
    /// The rows by intent.
    private let rows = Mutex<[IntentID: FakeWorkRow]>([:])

    /// An empty set of rows.
    init() {}

    /// Inserts the row of `intent`, after every row inserted before.
    func assign(_ intent: IntentID, to gap: GapID, priority: GapPriority) {
        rows.withLock { $0[intent] = FakeWorkRow(gap: gap, priority: priority, arrival: $0.count) }
    }

    /// Re-points the rows of `deleted` to `survivor`, keeping their intents.
    func repoint(_ deleted: GapID, to survivor: GapID) {
        rows.withLock { rows in
            for (intent, row) in rows where row.gap == deleted {
                rows[intent] = FakeWorkRow(gap: survivor, priority: row.priority, arrival: row.arrival)
            }
        }
    }

    /// The row of `intent`, ended when its gap is gone or `unavailable`.
    func assignment(for intent: IntentID, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> GapFillAssignment {
        guard let row = rows.withLock({ $0[intent] }), let fill = try snapshot.query(GapFillProbe.byID, row.gap.value).first,
            fill.fill != .unavailable
        else {
            return .ended
        }
        return .assigned(gap: row.gap, priority: row.priority)
    }

    /// The rows' intents, most urgent priority first, then the oldest row.
    func fillOrder(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [IntentID] {
        rows.withLock { rows in
            rows.sorted { $0.value.priority == $1.value.priority ? $0.value.arrival < $1.value.arrival : $0.value.priority < $1.value.priority }
                .map(\.key)
        }
    }
}

/// One fake work row.
private struct FakeWorkRow: Sendable {
    /// The gap.
    let gap: GapID
    /// Its priority.
    let priority: GapPriority
    /// How many rows were inserted before it.
    let arrival: Int
}

/// A gap's fill columns.
struct GapFillRow: Sendable, Equatable, SQLRowDecodable {
    /// `fill`.
    let fill: GapFill
    /// `attempts`.
    let attempts: Int64
    /// `last_failure`.
    let lastFailure: String?

    /// A row from its values.
    init(fill: GapFill, attempts: Int64, lastFailure: String?) {
        self.fill = fill
        self.attempts = attempts
        self.lastFailure = lastFailure
    }

    /// Decodes `fill, attempts, last_failure`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        fill = try row.code(GapFill.self, 0)
        attempts = try row.int64(1)
        lastFailure = try row.optionalText(2)
    }
}

/// Reads a gap's fill columns.
enum GapFillProbe: StoreQuery {
    /// By ID.
    case byID

    /// The gap.
    typealias Bindings = Int64
    /// The row.
    typealias Row = GapFillRow

    /// The SQL.
    var sql: StaticString { "SELECT fill, attempts, last_failure FROM timeline_gap WHERE gap_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
