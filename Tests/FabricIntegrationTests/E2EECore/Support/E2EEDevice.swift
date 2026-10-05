import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricWork
import Foundation
import Synchronization

/// One Fabric device's E2EE core against a real homeserver: its store, the five intent kinds of this package,
/// `CryptoIngest`, an intent engine run on demand, and a test-side `/sync` that feeds each response's head
/// sections to the ingest in one transaction, as DC's batch applier will (backbone 2.2 steps 2 and 3).
final class E2EEDevice: Sendable {
    /// The device.
    let own: OwnDevice
    /// Its store.
    let store: E2EEStore
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// The ingest.
    let ingest: CryptoIngest
    /// Creates intents in test transactions.
    let creator: IntentCreator
    /// The request sender every kind and the test sync use.
    let sender: any RequestSender
    /// The last applied `next_batch`.
    private let position = Mutex<SyncToken?>(nil)

    /// A device from its parts.
    private init(
        own: OwnDevice, store: E2EEStore, kinds: IntentKindRegistry, ingest: CryptoIngest, creator: IntentCreator,
        sender: any RequestSender
    ) {
        self.own = own
        self.store = store
        self.kinds = kinds
        self.ingest = ingest
        self.creator = creator
        self.sender = sender
    }

    /// A device of `account` sending through `sender`, with its Olm account created and its first upload queued.
    static func create(user: UserId, device: DeviceId, account: AccountKey, sender: any RequestSender) async throws -> E2EEDevice {
        let own = OwnDevice(user: user, device: device, account: account)
        let store = try await E2EEStore.create(account: account)
        let custody = ImmediateCustody()
        var kinds = IntentKindRegistry()
        try kinds.register(UploadKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(QueryKeysKind(device: own, sender: sender))
        try kinds.register(ClaimKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(SendToDeviceKind(device: own, sender: sender, custody: custody))
        let creator = IntentCreator(kinds: kinds)
        try kinds.register(RepairChannelKind(device: own, sender: sender, custody: custody, tracker: DeviceTracker(creator: creator)))
        let full = IntentCreator(kinds: kinds)
        let created = E2EEDevice(
            own: own, store: store, kinds: kinds, ingest: CryptoIngest(device: own, creator: full, sources: .detached), creator: full, sender: sender)
        let keys = KeyMaintenance(creator: full)
        _ = try await store.write { txn throws(StoreFailure) in try keys.createAccount(for: own, in: &txn) }
        return created
    }

    /// Runs the intent engine until no E2EE intent is pending, then stops it.
    func settle(timeout: Duration = .seconds(90)) async throws {
        let engine = makeEngine()
        let task = Task { try await engine.run() }
        defer { task.cancel() }
        while let next = try await store.read({ txn throws(StoreFailure) in try txn.query(LiveIntentProbe.live, NoBindings()) }).first {
            let outcome = try await Deadline.await(timeout, "intent \(next.kind) settles") { await engine.handle(for: next.id).outcome() }
            if case .engineStopped = outcome {
                throw E2EEDeviceError.engineStopped(next.kind)
            }
        }
        task.cancel()
        _ = await task.result
    }

    /// Runs the engine until `signal` fires, then stops it the way a killed process stops: whatever step was in
    /// flight never records.
    func run(untilSignalled signal: AsyncStream<Void>, timeout: Duration = .seconds(60)) async throws {
        let engine = makeEngine()
        let task = Task { try await engine.run() }
        defer { task.cancel() }
        try await Deadline.await(timeout, "the held request is issued") {
            var iterator = signal.makeAsyncIterator()
            _ = await iterator.next()
        }
        task.cancel()
        _ = await task.result
    }

    /// Syncs once with `timeout=0` and applies the response's to-device events and key metadata in one
    /// transaction; returns what the to-device step did.
    @discardableResult
    func sync() async throws -> SyncApplication {
        let since = position.withLock { $0 }
        let issuedAt = try await store.commitSeq()
        let received = try await sender.send(
            Sync(since: since, serverTimeout: .zero, profile: .standard), scope: own.scope,
            options: SendOptions(priority: .userInitiated, trace: TraceID.random()))
        guard case .memory(let bytes) = received.value.body else {
            throw E2EEDeviceError.spilledSync
        }
        let head = try SyncHead(json: try JSONDocument.parse(bytes).root)
        let context = IngestContext(
            continuity: since.map { .incremental(since: $0) } ?? .initial(previous: nil), nextBatch: head.nextBatch,
            issuedAtCommit: issuedAt, serverTime: received.serverDate, toDeviceCount: head.toDevice.count)
        let ingest = self.ingest
        let summary = try await store.write { txn throws(StoreFailure) in
            let summary = try ingest.applyToDevice(head.toDevice, context: context, in: &txn)
            try ingest.applyKeyMetadata(head.keyMetadata, context: context, in: &txn)
            return summary
        }
        position.withLock { $0 = head.nextBatch }
        return SyncApplication(summary: summary, serverTime: received.serverDate, body: bytes)
    }

    /// The device's identity and signing keys.
    func keys() async throws -> DeviceKeyPair {
        try await store.read { txn throws(StoreFailure) in
            guard case .found(let account) = try OlmAccountStore.account(in: txn) else {
                throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "no account"))
            }
            return DeviceKeyPair(
                curve25519: account.secrets.identityKey.publicKey, ed25519: account.secrets.signingKey.publicKey)
        }
    }

    /// An engine over this device's store and kinds.
    private func makeEngine() -> IntentEngine {
        IntentEngine(
            writer: store.writer, readers: store.readers, feed: store.feed, kinds: kinds, conditions: AlwaysOnline(),
            jitter: .none)
    }
}

/// What one test sync applied.
struct SyncApplication: Sendable {
    /// The to-device step's summary.
    let summary: ToDeviceSummary
    /// The response's `Date`.
    let serverTime: Knowledge<ServerInstant>
    /// The response bytes.
    let body: [UInt8]
}

/// A device's public keys.
struct DeviceKeyPair: Sendable, Equatable {
    /// The identity key.
    let curve25519: Curve25519PublicKey
    /// The signing key.
    let ed25519: Ed25519PublicKey
}

/// Why the device helper stopped.
enum E2EEDeviceError: Error {
    /// The engine stopped while an intent of this kind was live.
    case engineStopped(String)
    /// The sync body was spilled to disk, which `timeout=0` responses of these tests never are.
    case spilledSync
}

/// The custody of a device whose gate is confirmed and whose Keychain mirror is always written.
struct ImmediateCustody: OutboundCustody {
    /// Outbound crypto may run.
    func awaitOutboundAllowed() async {}

    /// Every watermark is mirrored.
    func awaitMirrored(_ watermark: CustodyWatermark) async -> MirrorReadiness {
        .mirrored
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

/// The live E2EE intents, oldest first.
enum LiveIntentProbe: StoreQuery {
    /// Pending or awaiting observation.
    case live

    /// No parameters.
    typealias Bindings = NoBindings
    /// One intent.
    typealias Row = LiveIntent

    /// The SQL.
    var sql: StaticString {
        "SELECT intent_id, kind FROM intent WHERE kind LIKE 'e2ee.%' AND state IN (1, 2) ORDER BY rowid"
    }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// One live intent.
struct LiveIntent: Sendable, SQLRowDecodable {
    /// Its ID.
    let id: IntentID
    /// Its kind.
    let kind: String

    /// Decodes `intent_id, kind`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            id = try IntentID(bytes: try row.blob(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
        kind = try row.text(1)
    }
}

/// A wait bounded by a deadline: the deadline is a guard against a hang, never a synchronisation.
enum Deadline {
    /// The value of `body`, or a failure naming `what` once `timeout` passes.
    static func await<Value: Sendable>(
        _ timeout: Duration, _ what: String, _ body: @escaping @Sendable () async -> Value
    ) async throws -> Value {
        try await withThrowingTaskGroup(of: Value.self) { group in
            group.addTask { await body() }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw DeadlineError.passed(what)
            }
            guard let first = try await group.next() else {
                throw DeadlineError.passed(what)
            }
            group.cancelAll()
            return first
        }
    }
}

/// A deadline passed.
enum DeadlineError: Error {
    /// Waiting for this passed its deadline.
    case passed(String)
}
