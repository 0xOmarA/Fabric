import FabricAPI
import FabricAccount
import FabricRichText
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNet
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestTime
import FabricWork
import Foundation

/// One ownership of Alice's store: the writer (proof of ownership), readers, change feed, intent kinds, EI's ingest
/// and DC's projections, and the sync engines built over them.
struct EngineOwner: Sendable {
    /// The fixture.
    let fixture: EngineFixture
    /// The fenced writer.
    let writer: FencedWriter
    /// Reader snapshots.
    let readers: ReaderPool
    /// The change feed.
    let feed: ChangeFeed
    /// The registered intent kinds.
    let kinds: IntentKindRegistry
    /// EI's ingest.
    let crypto: CryptoIngest
    /// Alice's device.
    let own: OwnDevice
    /// DC's projections as registered.
    let projections: [any Projection]

    /// Builds the owner's parts over `lease`, with EI asking `relevance` which waiting events would notify and
    /// `membership` whether Alice could see an event when it was sent.
    static func make(
        fixture: EngineFixture, lease: consuming OwnershipLease, relevance: any NotificationRelevance, membership: any EventMembershipSource
    ) throws -> EngineOwner {
        let net = fixture.net
        let me = net.alice.userID
        let own = OwnDevice(user: me, device: net.alice.deviceID, account: net.account)
        let projections: [any Projection] = [
            RelationsIndex(ownUser: me, plaintext: DecryptedRelationPlaintext()),
            RoomSummary(
                ownUser: me, plaintext: DecryptedRelationPlaintext(),
                previewWords: ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "spoiler, hidden", quote: "quote", codeBlock: "code block", listItem: "list item")),
            UnreadCounts(account: me, plaintext: DecryptedRelationPlaintext()), RoomListOrder(), SpaceGraph(),
        ]
        let feed = ChangeFeed()
        ScenarioAudit.register(store: fixture.store, sealing: fixture.keys, projections: projections)
        let writer = try FencedWriter(store: fixture.store, lease: lease, registry: try ProjectionRegistry(projections), sealing: fixture.keys, feed: feed)
        let readers = try ReaderPool(store: fixture.store, connections: ReaderCount(2), profile: .host, sealing: fixture.keys)
        let custody = ImmediateCustody()
        let sender = net.coordinator
        var kinds = IntentKindRegistry()
        let steps = StateSnapshotSteps(sender: sender, account: net.account, readers: readers, paths: fixture.store.paths, ingest: RoomStateIngest(account: me))
        try kinds.register(RepairRoomKind(steps: steps, account: me, projections: projections))
        try kinds.register(RefreshRoomStateKind(steps: steps))
        try kinds.register(ResolveSendersKind(sender: sender, account: net.account))
        try kinds.register(UploadKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(QueryKeysKind(device: own, sender: sender))
        try kinds.register(ClaimKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(SendToDeviceKind(device: own, sender: sender, custody: custody))
        try kinds.register(RequestKeyKind(device: own, sender: sender, custody: custody))
        try kinds.register(RepairChannelKind(device: own, sender: sender, custody: custody, tracker: DeviceTracker(creator: IntentCreator(kinds: kinds))))
        let sources = DecryptionSources(
            events: StoredEncryptedEvents(), membership: membership, relevance: relevance, backup: NoKeyBackup())
        return EngineOwner(
            fixture: fixture, writer: writer, readers: readers, feed: feed, kinds: kinds,
            crypto: CryptoIngest(device: own, creator: IntentCreator(kinds: kinds), sources: sources), own: own, projections: projections)
    }

    /// Writes the identity binding and Alice's Olm account the first time the store is owned.
    func prepareIdentity() async throws {
        let own = self.own
        let creator = IntentCreator(kinds: kinds)
        try await write { txn throws(StoreFailure) in
            guard try txn.query(BindingProbe.any, NoBindings()).isEmpty else {
                return
            }
            try txn.execute(TestBinding.insert, NoBindings(), effect: .bookkeeping)
            _ = try KeyMaintenance(creator: creator).createAccount(for: own, in: &txn)
        }
    }

    /// Records that this device has received since the epoch (`identity_binding.device_since`, which nothing in the
    /// engine tests' wiring writes), so every event of a test is newer than the device and an undecryptable one can
    /// be `keyNotYetReceived` (EI 1.20).
    func recordDeviceSinceEpoch() async throws {
        try await write { txn throws(StoreFailure) in
            try txn.execute(DeviceSince.epoch, NoBindings(), effect: .bookkeeping)
        }
    }

    /// The engine's parts over this owner, sending through `sender` (the coordinator unless given), its sends and byte
    /// counts external waits (`CoordinatorWait`).
    func parts(
        sender: (any RequestSender)? = nil, role: SyncRole = .app, observer: any SyncObserver = SilentSyncObserver(), ephemeral: EphemeralState = EphemeralState(),
        time: TimeSource? = nil
    ) -> SyncEngineParts {
        SyncEngineParts(
            store: fixture.store, writer: writer, readers: readers, sender: CoordinatorSends(base: sender ?? fixture.net.coordinator),
            bytes: CoordinatorBytes(coordinator: fixture.net.coordinator), crypto: crypto,
            verification: VerificationService(
                device: own, creator: IntentCreator(kinds: kinds), clock: LocalHomeserverClock(), room: UnavailableRoomTransport(),
                release: BlockedSendRelease(
                    context: EncryptionContext(device: own, facts: DCRoomFacts(account: fixture.alice), policy: FixedSharingPolicy(.crossSignedOrIdentityless), homeserverClock: LocalHomeserverClock(), time: .system), kinds: kinds)),
            kinds: kinds, user: fixture.alice, role: role,
            time: time ?? fixture.net.clocks.timeSource, observer: observer, ephemeral: ephemeral, jitter: .none)
    }

    /// Starts an engine over these parts in a task the caller stops through `stop`.
    func start(_ parts: SyncEngineParts, stop: SyncStopSwitch) -> Task<SyncStopReason, any Error> {
        let engine = SyncEngine(parts: parts, stop: stop)
        return Task { () async throws -> SyncStopReason in try await engine.run() }
    }

    /// Runs `engine` until `condition` holds on a snapshot (or `timeout` passes), then stops it as a terminating
    /// process would and returns the stop's reason.
    @discardableResult
    func sync(
        _ engine: SyncEngine, stop: SyncStopSwitch, timeout: Duration = .seconds(60),
        until condition: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Bool
    ) async throws -> SyncStopReason {
        let task = Task { () async throws -> SyncStopReason in try await engine.run() }
        do {
            try await eventually("the store reaches the awaited state", timeout: timeout) {
                try await readers.read(condition).value
            }
        } catch {
            stop.request(.terminating)
            _ = try? await task.value
            throw error
        }
        stop.request(.terminating)
        return try await task.value
    }

    /// Runs one engine on a fresh stop until `condition` holds.
    @discardableResult
    func syncOnce(
        observer: any SyncObserver = SilentSyncObserver(), time: TimeSource? = nil, timeout: Duration = .seconds(60),
        until condition: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Bool
    ) async throws -> SyncStopReason {
        let stop = SyncStopSwitch()
        return try await sync(SyncEngine(parts: parts(observer: observer, time: time), stop: stop), stop: stop, timeout: timeout, until: condition)
    }

    /// Runs the intent engine until no live intent of `prefix` is left.
    func settleIntents(prefix: String, timeout: Duration = .seconds(90)) async throws {
        let engine = IntentEngine(writer: writer, readers: readers, feed: feed, kinds: kinds, conditions: AlwaysOnline(), time: .system, jitter: .none)
        let task = Task { try await engine.run() }
        defer { task.cancel() }
        try await eventually("every \(prefix) intent settles", timeout: timeout) {
            try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(LiveIntentsOfKind.live, prefix + "%") }.value.isEmpty
        }
        task.cancel()
        _ = await task.result
    }

    /// Releases ownership (the writer closes and the lock goes).
    func release() async {
        await writer.release()
    }

    /// Runs `body` in one fenced write.
    @discardableResult
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        let now = ContinuousClock.now
        return try await writer.write(.commandImport(.random()), context: CommitContext(attention: .none, now: now, receivedAt: now), body).value
    }

    /// Runs `body` on a reader snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }
}

/// Whether the identity binding exists.
private enum BindingProbe: StoreQuery {
    /// Any row.
    case any

    /// No parameters.
    typealias Bindings = NoBindings
    /// A row's ID.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT id FROM identity_binding" }
    /// `account`.
    var module: SchemaModuleID { .account }
}

/// The live intents whose kind matches a pattern.
enum LiveIntentsOfKind: StoreQuery {
    /// Pending or awaiting observation.
    case live

    /// The `LIKE` pattern.
    typealias Bindings = String
    /// The kind.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT kind FROM intent WHERE kind LIKE ?1 AND state IN (1, 2)" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// Sets `identity_binding.device_since`.
private enum DeviceSince: StoreStatement {
    /// To the epoch.
    case epoch

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "UPDATE identity_binding SET device_since = 0 WHERE id = 1" }
    /// `account`.
    var module: SchemaModuleID { .account }
}
