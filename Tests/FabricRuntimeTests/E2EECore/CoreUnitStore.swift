import FabricAPI
import FabricCore
import FabricE2EE
import FabricStore
import FabricWork
import Foundation

/// A bound crypto store with this package's intent kinds registered (their requests go to `sender`, which by
/// default nothing reaches) and the ingest of one device, for the unit tests of the E2EE core.
struct CoreUnitStore {
    /// The store and its writer.
    let bound: BoundStore
    /// The writer's change feed, which an intent engine over the store subscribes to.
    let feed: ChangeFeed
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// The device.
    let own: OwnDevice
    /// Creates intents.
    let creator: IntentCreator
    /// The ingest.
    let ingest: CryptoIngest

    /// A fresh bound store for `@alice:fabric.test` on `ALICEDEVICE` whose kinds send through `sender`.
    static func make(sender: any RequestSender = UnreachableServer()) async throws -> CoreUnitStore {
        let fixture = try CryptoStore.fresh()
        let feed = ChangeFeed()
        let lease = try await FileLeaseAcquirer(modules: fixture.modules).acquire(fixture.store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: fixture.store, lease: lease, registry: .empty, sealing: fixture.keys, feed: feed)
        try await CryptoStore.write(writer) { txn throws(StoreFailure) in try RawBinding.insert(in: &txn) }
        let bound = BoundStore(fixture: fixture, writer: writer)
        let own = OwnDevice(
            user: try UserId("@alice:fabric.test"), device: try DeviceId("ALICEDEVICE"), account: bound.fixture.store.account)
        let custody = OpenCustody()
        var kinds = IntentKindRegistry()
        try kinds.register(UploadKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(QueryKeysKind(device: own, sender: sender))
        try kinds.register(ClaimKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(SendToDeviceKind(device: own, sender: sender, custody: custody))
        try kinds.register(
            RepairChannelKind(device: own, sender: sender, custody: custody, tracker: DeviceTracker(creator: IntentCreator(kinds: kinds))))
        let creator = IntentCreator(kinds: kinds)
        return CoreUnitStore(
            bound: bound, feed: feed, kinds: kinds, own: own, creator: creator, ingest: CryptoIngest(device: own, creator: creator, sources: .detached))
    }

    /// Runs an intent engine over the store until the intent `id` settles, then stops it.
    func runEngine(until id: IntentID) async throws -> IntentOutcome {
        let engine = IntentEngine(
            writer: bound.writer, readers: try bound.fixture.readers(), feed: feed, kinds: kinds, conditions: AlwaysOnline(),
            jitter: .none)
        let task = Task { try await engine.run() }
        let outcome = await engine.handle(for: id).outcome()
        task.cancel()
        _ = await task.result
        return outcome
    }

    /// Runs `body` in one write.
    @discardableResult
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await CryptoStore.write(bound.writer, body).value
    }

    /// Runs `body` on a fresh snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await CryptoStore.read(try bound.fixture.readers(), body)
    }

    /// The live intents of `kind`, oldest first, with their payloads' JSON text.
    func intents(of kind: IntentKindID) async throws -> Int64 {
        try await read { txn throws(StoreFailure) in try txn.query(UnitIntentCount.ofKind, kind.rawValue).first ?? 0 }
    }
}

/// A request sender no test here reaches.
struct UnreachableServer: RequestSender {
    /// Refuses.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        throw .cancelled
    }

    /// Refuses.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        throw .cancelled
    }
}

/// A homeserver that rejects every request with `M_FORBIDDEN`, a definitive rejection.
struct ForbiddingServer: RequestSender {
    /// Rejects.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        throw .rejected(.forbidden, status: 403)
    }

    /// Rejects.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        throw .rejected(.forbidden, status: 403)
    }
}

/// The network is always up and credentials never change.
struct AlwaysOnline: WorkConditions {
    /// A satisfied path.
    func current() -> WorkConditionSnapshot {
        WorkConditionSnapshot(path: .satisfied, credentials: CredentialEpoch(1))
    }

    /// No changes.
    func events() -> AsyncStream<WorkConditionEvent> {
        AsyncStream { $0.finish() }
    }
}

/// Custody that never waits.
struct OpenCustody: OutboundCustody {
    /// Outbound crypto may run.
    func awaitOutboundAllowed() async {}

    /// Every watermark is mirrored.
    func awaitMirrored(_ watermark: CustodyWatermark) async -> MirrorReadiness {
        .mirrored
    }
}

/// Counts the live intents of one kind.
private enum UnitIntentCount: StoreQuery {
    /// Pending or awaiting observation.
    case ofKind

    /// The kind.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM intent WHERE kind = ? AND state IN (1, 2)" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
