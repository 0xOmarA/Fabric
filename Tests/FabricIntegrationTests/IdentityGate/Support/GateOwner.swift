import FabricAPI
import FabricAccount
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestTime
import FabricWork
import Foundation

/// One lease of a `GateDevice`'s store: the writer, readers and feed, the custody mirror following the commits,
/// the E2EE kinds wired to the gate's custody, `e2ee.confirmIdentity` over DC's editor and the registry, the
/// encryption service, and an intent engine run on demand. Everything runs on the device's manual clock, and the
/// mirror's post-commit hook is a tracked task of it, so a drive's idle never holds while the mirror writes.
final class GateOwner: Sendable {
    /// The device.
    let own: OwnDevice
    /// The fenced writer.
    let writer: FencedWriter
    /// Reader snapshots.
    let readers: ReaderPool
    /// The change feed.
    let feed: ChangeFeed
    /// The lease's mirror.
    let mirror: CustodyMirror
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// The identity gate.
    let gate: IdentityGate
    /// The encryption service.
    let service: EncryptionService
    /// The ingest.
    let ingest: CryptoIngest
    /// Key maintenance.
    let keys: KeyMaintenance
    /// The device this owner belongs to.
    private let device: GateDevice
    /// The post-commit hook of the mirror.
    private let following: Task<Void, Never>

    /// The device's clocks.
    var time: ManualTimeSource {
        device.time
    }

    /// The drives of every owner of the device.
    var driver: OutcomeDriver {
        device.driver
    }

    /// An owner from its parts.
    private init(
        device: GateDevice, writer: FencedWriter, readers: ReaderPool, feed: ChangeFeed, mirror: CustodyMirror,
        kinds: IntentKindRegistry, following: Task<Void, Never>
    ) {
        self.device = device
        own = device.own
        self.writer = writer
        self.readers = readers
        self.feed = feed
        self.mirror = mirror
        self.kinds = kinds
        self.following = following
        let creator = IntentCreator(kinds: kinds)
        gate = IdentityGate(creator: creator)
        let context = EncryptionContext(
            device: device.own, facts: DataCoreRoomFacts(account: device.own.user), policy: FixedSharingPolicy(.crossSignedOrIdentityless), homeserverClock: device.clock, time: device.time.timeSource)
        service = EncryptionService(context: context, creator: creator)
        ingest = CryptoIngest(device: device.own, creator: creator, sources: .detached)
        keys = KeyMaintenance(creator: creator)
    }

    /// Opens the store for `device` after its custody check found `identity`.
    static func start(device: GateDevice, identity: BoundIdentity) async throws -> GateOwner {
        let sealing = device.custodian.sealingKey(for: device.own.account)
        let lease = try await FileLeaseAcquirer(modules: device.modules).acquire(device.location, as: .app, wait: .immediate)
        let feed = ChangeFeed()
        let writer = try FencedWriter(store: device.location, lease: lease, registry: .empty, sealing: sealing, feed: feed)
        let readers = try ReaderPool(store: device.location, connections: ReaderCount(2), profile: .host, sealing: sealing)
        let mirror = CustodyMirror(
            lease: writer, identity: identity, watermarks: StoreWatermarkSource(readers: readers), maintainer: device.custodian.maintainer)
        let custody = GateCustody(gate: IdentityGateObserver(readers: readers, feed: feed, time: device.time.timeSource), mirror: mirror)
        var kinds = try coreKinds(own: device.own, sender: device.sender, custody: custody, readers: readers)
        let context = EncryptionContext(
            device: device.own, facts: DataCoreRoomFacts(account: device.own.user), policy: FixedSharingPolicy(.crossSignedOrIdentityless), homeserverClock: device.clock, time: device.time.timeSource)
        try kinds.register(CompleteSharesKind(context: context, creator: IntentCreator(kinds: kinds)))
        let editor = SharedDocumentEditor(account: device.own.user, accountKey: device.own.account, sender: device.sender)
        try kinds.register(
            ConfirmIdentityKind(
                marker: try FabricRuntime.SharedDocumentMarkerEditor(device: device.own.device, editor: editor),
                retirements: RegistryRetirements(registry: device.registry, account: device.own.account)))
        try kinds.register(
            AccountOperationKind<DeleteDevicesOperation>(
                context: OperationContext(
                    sender: device.sender, account: device.own.account, user: device.own.user, homeserver: device.homeserver,
                    facts: UnrecordedServerFacts())))
        let commits = feed.subscribeToEveryCommit()
        let following = device.time.activity.root("test.gateOwner.mirror") { await mirror.follow(commits) }
        return GateOwner(device: device, writer: writer, readers: readers, feed: feed, mirror: mirror, kinds: kinds, following: following)
    }

    /// The kinds the creation transaction needs (the Olm account queues its first upload).
    static func creationKinds(own: OwnDevice, sender: any RequestSender, readers: ReaderPool) throws -> IntentKindRegistry {
        try coreKinds(own: own, sender: sender, custody: ImmediateCustody(), readers: readers)
    }

    /// The E2EE core kinds over `custody`, the to-device kind reading trust through `readers`.
    private static func coreKinds(own: OwnDevice, sender: any RequestSender, custody: any OutboundCustody, readers: ReaderPool) throws
        -> IntentKindRegistry
    {
        var kinds = IntentKindRegistry()
        try kinds.register(UploadKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(QueryKeysKind(device: own, sender: sender))
        try kinds.register(ClaimKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(SendToDeviceKind(device: own, sender: sender, custody: custody, readers: readers))
        try kinds.register(RepairChannelKind(device: own, sender: sender, custody: custody, tracker: DeviceTracker(creator: IntentCreator(kinds: kinds))))
        return kinds
    }

    /// The commit context of test writes, stamped on the device's continuous clock.
    var context: CommitContext {
        device.commitContext
    }

    /// Ends the lease: the mirror's write finishes, then the writer closes.
    func stop() async {
        await mirror.finish()
        following.cancel()
        _ = await following.value
        await writer.release()
    }

    /// Runs `body` in one fenced write and returns its value.
    @discardableResult
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await writer.write(.commandImport(TraceID.random()), context: context, body).value
    }

    /// Runs `body` on one reader snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }

    /// Runs an engine through the driver until no E2EE intent is live, then stops it.
    func settle() async throws {
        _ = try await withEngine { _ in
            try await self.driver.drive("every live intent settles", mode: .strict(OutcomeDriver.standardPassable)) { () async throws -> Bool? in
                try await self.read { txn throws(StoreFailure) in try txn.query(LiveIntentProbe.live, NoBindings()) }.isEmpty ? true : nil
            }
        }
    }

    /// Runs an engine through the driver until `id` settles and returns how it ended.
    func outcome(of id: IntentID) async throws -> IntentOutcome {
        let engine = makeEngine()
        let watch = await engine.watch(id)
        return try await running(engine) {
            try await self.driver.drive("intent \(id) settles", mode: .strict(OutcomeDriver.standardPassable)) { watch.settled }
        }
    }

    /// Runs the engine until `signal` fires, then stops it the way a killed process stops. The loop starts as a
    /// tracked task without waiting for quiescence: a held request keeps its step busy until the kill.
    func run(untilSignalled signal: AsyncStream<Void>) async throws {
        let engine = makeEngine()
        let loop = time.activity.root("work.intentEngine") { _ = try? await engine.run() }
        await NamedWait.until("the held request is answered") {
            var iterator = signal.makeAsyncIterator()
            _ = await iterator.next()
        }
        loop.cancel()
        await NamedWait.until("the killed engine ends") { await loop.value }
    }

    /// Queues a replenishing key upload, as a sync reporting three one-time keys on the server does.
    func queueKeyUpload() async throws {
        let keys = self.keys
        let counts = try OneTimeKeyCounts(json: try JSONDocument.parse(Array(#"{"signed_curve25519":3}"#.utf8)).root)
        let issued = try CommitSeq(try await read { txn throws(StoreFailure) in try txn.query(CommitProbe.current, NoBindings()).first ?? 0 })
        _ = try await write { txn throws(StoreFailure) in try keys.applyCounts(.known(counts), issuedAt: issued, in: &txn) }
    }

    /// The state of intent `id`, `nil` once it has no row.
    func state(of id: IntentID) async throws -> IntentState? {
        try await read { txn throws(StoreFailure) -> IntentState? in
            guard case .found(let header) = try IntentRecords.header(of: id, in: txn) else {
                return nil
            }
            return header.state
        }
    }

    /// Runs `body` while an intent engine over this store runs as a tracked task of the device's clocks, then stops
    /// the engine the way a killed process stops: whatever step was in flight never records.
    func withEngine<Result: Sendable>(_ body: (IntentEngine) async throws -> Result) async throws -> Result {
        let engine = makeEngine()
        return try await running(engine) { try await body(engine) }
    }

    /// Starts `engine`'s loop as a tracked task of the device's clocks, runs `body`, and stops the engine whatever
    /// `body` did.
    private func running<Result: Sendable>(_ engine: IntentEngine, _ body: () async throws -> Result) async throws -> Result {
        _ = try await engine.runUntilQuiescent()
        let result: Swift.Result<Result, any Error>
        do {
            result = .success(try await body())
        } catch {
            result = .failure(error)
        }
        await engine.stop()
        return try result.get()
    }

    /// An engine over this store on the device's clocks.
    private func makeEngine() -> IntentEngine {
        IntentEngine(writer: writer, readers: readers, feed: feed, kinds: kinds, conditions: AlwaysOnline(), time: time.timeSource, jitter: .none)
    }

    /// The binding's crypto columns.
    func binding() async throws -> CryptoBinding {
        try await read { txn throws(StoreFailure) in
            guard case .bound(let binding) = try IdentityBindingStore.binding(in: txn) else {
                throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "no binding"))
            }
            return binding
        }
    }

    /// The one-time-key counter.
    func keyCounter() async throws -> KeyCounter {
        try await read { txn throws(StoreFailure) in
            guard case .found(let account) = try OlmAccountStore.account(in: txn) else {
                throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "no account"))
            }
            return account.nextKeyCounter
        }
    }

    /// The live E2EE intents' kinds.
    func liveIntentKinds() async throws -> [String] {
        try await read { txn throws(StoreFailure) in try txn.query(LiveIntentProbe.live, NoBindings()) }.map(\.kind)
    }

    /// The room's outbound session and its retirement mark, if it has one.
    func outboundSession(of room: RoomId) async throws -> GateOutboundView? {
        try await read { txn throws(StoreFailure) in
            guard case .interned(let nid) = try txn.lookup(room), case .found(let stored) = try OutboundMegolmStore.session(for: nid, in: txn)
            else {
                return nil
            }
            return GateOutboundView(sessionId: stored.state.sessionId.value, retirement: stored.retirement, messages: stored.messages)
        }
    }

    /// The prekey IDs of `kind` in `state`.
    func preKeyIds(_ kind: PreKeyKind, _ state: PreKeyState) async throws -> [PreKeyId] {
        try await read { txn throws(StoreFailure) in try PreKeyStore.keys(kind, state: state, in: txn).map(\.id) }
    }

    /// The last authoritative one-time key count.
    func oneTimeKeyReport() async throws -> OneTimeKeyReportRead {
        try await read { txn throws(StoreFailure) in try OneTimeKeyReportStore.report(in: txn) }
    }
}

/// A room's outbound session as the tests compare it.
struct GateOutboundView: Sendable, Equatable {
    /// The session ID.
    let sessionId: String
    /// Whether `encrypt` may still use it.
    let retirement: SessionRetirement
    /// Messages encrypted with it.
    let messages: Int64
}
