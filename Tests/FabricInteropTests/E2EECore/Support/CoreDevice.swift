import CryptoKit
import FabricAccount
import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricSync
import FabricWork
import Foundation

/// One Fabric device's E2EE core over a temporary account store (DC's modules, `account` and `e2ee`), with
/// this package's intent kinds sending through `sender`, `CryptoIngest`, and an intent engine run on demand.
/// Its one-time and fallback keys are published locally, as an upload the server accepted leaves them.
struct CoreDevice: Sendable {
    /// The device.
    let own: OwnDevice
    /// The fenced writer.
    let writer: FencedWriter
    /// Reader snapshots.
    let readers: ReaderPool
    /// The change feed.
    let feed: ChangeFeed
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// Creates intents in test transactions.
    let creator: IntentCreator
    /// The ingest.
    let ingest: CryptoIngest

    /// A device of `@alice:fabric.test` with its Olm account and `oneTimeKeys` published one-time keys and a
    /// published fallback key.
    static func create(sender: any RequestSender, oneTimeKeys: Int64) async throws -> CoreDevice {
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let own = OwnDevice(user: try UserId("@alice:fabric.test"), device: try DeviceId("ALICEDEVICE"), account: account)
        let folder = FileManager.default.temporaryDirectory.appending(path: "fabric-e2ee-core-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let location = StoreLocation(root: FabricPaths(root: folder), account: account)
        let modules = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [AccountModule.self, E2EEModule.self])
        _ = try AccountStoreFile.create(location, modules: modules, creator: .app)
        let keys = CoreSealingKey()
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(location, as: .app, wait: .immediate)
        let feed = ChangeFeed()
        let custody = CoreCustody()
        var kinds = IntentKindRegistry()
        try kinds.register(UploadKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(QueryKeysKind(device: own, sender: sender))
        try kinds.register(ClaimKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(SendToDeviceKind(device: own, sender: sender, custody: custody))
        try kinds.register(
            RepairChannelKind(device: own, sender: sender, custody: custody, tracker: DeviceTracker(creator: IntentCreator(kinds: kinds))))
        let creator = IntentCreator(kinds: kinds)
        let device = CoreDevice(
            own: own, writer: try FencedWriter(store: location, lease: lease, registry: .empty, sealing: keys, feed: feed),
            readers: try ReaderPool(store: location, connections: ReaderCount(2), profile: .host, sealing: keys), feed: feed,
            kinds: kinds, creator: creator, ingest: CryptoIngest(device: own, creator: creator, sources: .detached))
        try await device.write { txn throws(StoreFailure) in try txn.execute(CoreBinding.insert, NoBindings(), effect: .bookkeeping) }
        try await device.publishLocally(oneTimeKeys: oneTimeKeys)
        return device
    }

    /// Runs `body` in one fenced write and returns its value.
    @discardableResult
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        let now = ContinuousClock.now
        return try await writer.write(
            .commandImport(TraceID.random()), context: CommitContext(attention: .none, now: now, receivedAt: now), body
        ).value
    }

    /// Runs `body` on one reader snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }

    /// The device's public keys.
    func keys() async throws -> CoreKeys {
        try await read { txn throws(StoreFailure) in
            guard case .found(let account) = try OlmAccountStore.account(in: txn) else {
                throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "no account"))
            }
            return CoreKeys(curve25519: account.secrets.identityKey.publicKey, ed25519: account.secrets.signingKey.publicKey)
        }
    }

    /// Runs the intent engine until no E2EE intent is pending, then stops it.
    func settle(timeout: Duration = .seconds(60)) async throws {
        let engine = makeEngine()
        let task = Task { try await engine.run() }
        defer { task.cancel() }
        while let next = try await read({ txn throws(StoreFailure) in try txn.query(CoreLiveIntents.live, NoBindings()) }).first {
            let outcome = try await CoreDeadline.await(timeout, "intent \(next.kind) settles") { await engine.handle(for: next.id).outcome() }
            if case .engineStopped = outcome {
                throw CoreDeviceError.engineStopped(next.kind)
            }
        }
        task.cancel()
        _ = await task.result
    }

    /// Runs the engine until `signal` fires, then stops it the way a killed process stops.
    func run(untilSignalled signal: AsyncStream<Void>, timeout: Duration = .seconds(60)) async throws {
        let engine = makeEngine()
        let task = Task { try await engine.run() }
        defer { task.cancel() }
        try await CoreDeadline.await(timeout, "the held request is issued") {
            var iterator = signal.makeAsyncIterator()
            _ = await iterator.next()
        }
        task.cancel()
        _ = await task.result
    }

    /// Generates the account and one batch, and publishes it as an accepted upload would.
    private func publishLocally(oneTimeKeys: Int64) async throws {
        let own = self.own
        let maintenance = KeyMaintenance(creator: creator)
        try await write { txn throws(StoreFailure) in
            _ = try maintenance.createAccount(for: own, in: &txn)
            guard case .found(let account) = try OlmAccountStore.account(in: txn) else {
                throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "no account"))
            }
            let batch = IntentID.random()
            let plan = UploadPlan(oneTimeKeys: oneTimeKeys, fallback: .include, deviceKeys: .include)
            guard case .generated = try KeyBatchGeneration.generate(plan, account: account, device: own, batch: batch, in: &txn) else {
                throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "no batch"))
            }
            try PreKeyStore.markPublished(batch: batch, now: ServerInstant(milliseconds: 1_000), in: &txn)
            try OlmAccountStore.setDeviceKeysState(.published, in: &txn)
            try txn.execute(CoreIntentWipe.all, NoBindings(), effect: .bookkeeping)
        }
    }

    /// An engine over this device's store and kinds.
    private func makeEngine() -> IntentEngine {
        IntentEngine(writer: writer, readers: readers, feed: feed, kinds: kinds, conditions: CoreOnline(), jitter: .none)
    }
}

/// A device's public keys.
struct CoreKeys: Sendable, Equatable {
    /// The identity key.
    let curve25519: Curve25519PublicKey
    /// The signing key.
    let ed25519: Ed25519PublicKey
}

/// Why the device helper stopped.
enum CoreDeviceError: Error {
    /// The engine stopped while an intent of this kind was live.
    case engineStopped(String)
}

/// One fixed sealing key.
final class CoreSealingKey: SealingKeyProvider {
    /// The key.
    private let key: SealingKey

    /// A key derived from a fixed label.
    init() {
        let bytes = Array(SHA256.hash(data: Data("fabric e2ee core interop".utf8)))
        guard let key = try? SealingKey(SecretBytes(bytes)) else {
            preconditionFailure("a SHA-256 digest is 32 bytes")
        }
        self.key = key
    }

    /// The key.
    func currentSealingKey() -> SealingKeyRead {
        .available(key)
    }
}

/// The custody of a device whose gate is confirmed and whose mirror is always written.
struct CoreCustody: OutboundCustody {
    /// Outbound crypto may run.
    func awaitOutboundAllowed() async {}

    /// Every watermark is mirrored.
    func awaitMirrored(_ watermark: CustodyWatermark) async -> MirrorReadiness {
        .mirrored
    }
}

/// The network is always up.
struct CoreOnline: WorkConditions {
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
enum CoreLiveIntents: StoreQuery {
    /// Pending or awaiting observation.
    case live

    /// No parameters.
    typealias Bindings = NoBindings
    /// One intent.
    typealias Row = CoreIntent

    /// The SQL.
    var sql: StaticString { "SELECT intent_id, kind FROM intent WHERE kind LIKE 'e2ee.%' AND state IN (1, 2) ORDER BY rowid" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// One live intent.
struct CoreIntent: Sendable, SQLRowDecodable {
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

/// The identity binding login writes, at watermark 0 with a confirmed gate.
enum CoreBinding: StoreStatement {
    /// The insert.
    case insert

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO identity_binding
          (id, store_id, user_nid, device_id, host_uuid, key_check, watermark, watermark_commit, boot_session, gate,
           device_since, created_build)
        VALUES (1, zeroblob(16), 1, 'ALICEDEVICE', zeroblob(16), zeroblob(32), 0, NULL, zeroblob(16), 2, NULL, 1)
        """
    }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// Removes every intent: the upload the account creation queued is published by hand here.
enum CoreIntentWipe: StoreStatement {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "DELETE FROM intent" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// A wait bounded by a deadline: the deadline guards against a hang, it never synchronises.
enum CoreDeadline {
    /// The value of `body`, or a failure naming `what` once `timeout` passes.
    static func await<Value: Sendable>(
        _ timeout: Duration, _ what: String, _ body: @escaping @Sendable () async -> Value
    ) async throws -> Value {
        try await withThrowingTaskGroup(of: Value.self) { group in
            group.addTask { await body() }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw CoreDeadlineError.passed(what)
            }
            guard let first = try await group.next() else {
                throw CoreDeadlineError.passed(what)
            }
            group.cancelAll()
            return first
        }
    }
}

/// A deadline passed.
enum CoreDeadlineError: Error {
    /// Waiting for this passed its deadline.
    case passed(String)
}
