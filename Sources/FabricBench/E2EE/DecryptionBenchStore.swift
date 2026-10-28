internal import FabricAccount
internal import FabricCore
internal import FabricCrypto
internal import FabricE2EE
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import FabricSync
internal import FabricTestDoubles
internal import FabricWork
internal import Foundation

/// An account store with FabricE2EE's tables and the decryption service over it, for the EI benchmarks (EI 4.5).
///
/// The store holds DC's modules, FabricAccount's `account` and FabricE2EE's `e2ee`, as `AccountRuntime`
/// composes them. Its identity binding is written as login writes it, and `device_since` is set before every
/// event of the scenarios, as the first committed sync batch sets it, so an event whose key has not arrived is
/// classified `keyNotYetReceived` and waits for its key exactly as in the app. The decryption service reads DC's
/// stored events from `events`, finds every event visible, reads notification relevance from `relevance` and
/// has no key backup; key requests are created through `RequestKeyKind` and never sent, because no intent
/// engine runs. Sessions and events are made with Fabric's own Megolm: the benchmarks measure time, and the
/// interop suite checks the cryptography against vodozemac.
///
/// ```swift
/// let store = try await DecryptionBenchStore.create(in: try workspace.freshFolder())
/// let session = try BenchSession.encrypt(count: 10, label: "r0", from: store.sender, in: room)
/// let refs = try await store.store([session], in: room)
/// ```
struct DecryptionBenchStore: Sendable {
    /// The writer.
    let writer: FencedWriter
    /// The app's readers, which DC's prepare stage pre-decrypts on.
    let readers: ReaderPool
    /// This device.
    let device: OwnDevice
    /// Creates intents; its registry holds `RequestKeyKind`.
    let creator: IntentCreator
    /// DC's stored encrypted events.
    let events: BenchStoredEvents
    /// Which events would notify.
    let relevance: BenchRelevance
    /// The device that creates every session of the scenarios.
    let sender: BenchSender

    /// When the device's first sync batch committed: before every event of the scenarios.
    static let deviceSince = ServerInstant(milliseconds: 1_000)
    /// When every event of the scenarios was sent.
    static let sentAt = ServerInstant(milliseconds: 2_000)

    /// Creates the store under `folder`, acquires it as the app and writes its identity binding.
    static func create(in folder: URL) async throws(SyntheticSeedingError) -> DecryptionBenchStore {
        let secrets = EphemeralSecretStore()
        do throws(EphemeralSecretStoreError) {
            try secrets.provisionSealingKey(.sealingKey, seed: 11)
        } catch {
            throw .secrets(error)
        }
        let modules: SchemaModuleSet
        do throws(SchemaModuleSetError) {
            modules = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [AccountModule.self, E2EEModule.self])
        } catch {
            throw .modules(error)
        }
        let identity: BenchIdentity
        do throws(StoreFailure) {
            identity = try BenchIdentity.make()
        } catch {
            throw .store(error)
        }
        let location = StoreLocation(root: FabricPaths(root: folder), account: identity.key)
        let sealing = secrets.sealingKeyProvider(for: .sealingKey)
        let writer: FencedWriter
        let readers: ReaderPool
        do {
            _ = try AccountStoreFile.create(location, modules: modules, creator: .app)
            let lease = try await FileLeaseAcquirer(modules: modules, build: BuildIdentity.buildNumber)
                .acquire(location, as: .app, wait: .immediate)
            writer = try FencedWriter(store: location, lease: lease, registry: .empty, sealing: sealing, feed: ChangeFeed())
            readers = try ReaderPool(store: location, connections: ReaderCount.forRole(.app), profile: .app, sealing: sealing)
        } catch let failure as StoreFailure {
            throw .store(failure)
        } catch let failure as OwnershipFailure {
            throw .ownership(failure)
        } catch {
            throw .store(.constraint(ConstraintName(kind: .storeInvariant, detail: "decryption bench store")))
        }
        let device = OwnDevice(user: identity.user, device: identity.device, account: identity.key)
        do throws(StoreFailure) {
            let binding = try identity.binding()
            try await write(writer) { txn throws(StoreFailure) in
                try IdentityBindingRecord.create(binding, in: &txn)
                try txn.execute(BenchDeviceSince.set, deviceSince.milliseconds, effect: .bookkeeping)
            }
            var kinds = IntentKindRegistry()
            try BenchInvariant.lifted("request key kind") { () throws(IntentRegistrationError) in
                try kinds.register(RequestKeyKind(device: device, sender: FakeRequestSender(time: .system), custody: BenchCustody()))
            }
            return DecryptionBenchStore(
                writer: writer, readers: readers, device: device, creator: IntentCreator(kinds: kinds), events: BenchStoredEvents(),
                relevance: BenchRelevance(), sender: try BenchSender.generate(identity.peer, device: "BOBDEVICE"))
        } catch {
            throw .store(error)
        }
    }

    /// A fresh ingest and decryption service over the store, with its own meter and ratchet cache, as a relaunch
    /// builds them.
    func ingest() -> CryptoIngest {
        CryptoIngest(
            device: device, creator: creator,
            sources: DecryptionSources(events: events, membership: BenchVisibleMembership(), relevance: relevance, backup: NoKeyBackup()))
    }

    /// Runs `body` in one commit.
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws(StoreFailure)
        -> Value
    {
        try await Self.write(writer, body)
    }

    /// Runs `body` on a snapshot of the readers.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws(StoreFailure)
        -> Value
    {
        try await readers.read(body).value
    }

    /// Stores the events of `sessions` in `room` in one commit, as DC's merge does, and registers them as DC's
    /// stored events.
    func store(_ sessions: [BenchSession], in room: RoomId) async throws(StoreFailure) -> [EncryptedEventRef] {
        let sender = sender.user
        let built = sessions.flatMap(\.events)
        let refs = try await write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            return try built.map { event throws(StoreFailure) in
                EncryptedEventRef(
                    nid: try txn.intern(event.id, receivedIn: roomNid).nid, id: event.id, sender: sender, originServerTimestamp: Self.sentAt,
                    content: event.content)
            }
        }
        events.add(refs.map { StoredEncryptedEvent(room: room, event: $0) })
        return refs
    }

    /// Delivers `copies` through `decryption` in one commit: each is merged and the waiting events of every
    /// delivered session decrypt within the transaction's inline budget.
    func deliver(_ copies: [BenchCopy], through decryption: DecryptionService) async throws(StoreFailure) -> DeliverySummary {
        let sender = sender
        return try await write { txn throws(StoreFailure) in
            let owner = try txn.intern(sender.user)
            let inbound = try copies.map { copy throws(StoreFailure) in
                InboundCopy(
                    state: copy.state, room: try txn.intern(copy.room),
                    sender: InboundSender(curve: sender.curve, user: owner, claimedEd25519: sender.ed25519), provenance: copy.provenance,
                    sharedHistory: .notShared)
            }
            return try decryption.deliver(inbound, in: &txn)
        }
    }

    /// Runs DC's batch step for `refs` of `room` in one commit, reusing `prepared` where it is still valid.
    func decrypt(_ refs: [EncryptedEventRef], in room: RoomId, prepared: PreparedDecryptions, with ingest: CryptoIngest)
        async throws(StoreFailure) -> RoomDecryptionSummary
    {
        try await write { txn throws(StoreFailure) in try ingest.decryptRoomEvents(refs, room: room, prepared: prepared, in: &txn) }
    }

    /// Releases the writer's lease.
    func release() async {
        await writer.release()
    }

    /// Runs `body` in one commit of `writer`.
    private static func write<Value: Sendable>(
        _ writer: FencedWriter, _ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value
    ) async throws(StoreFailure) -> Value {
        let now = ContinuousClock.now
        return try await writer.write(.commandImport(TraceID.random()), context: CommitContext(attention: .none, now: now, receivedAt: now), body)
            .value
    }
}

/// The constant identifiers of the account and of the peer that sends every event.
private struct BenchIdentity {
    /// The account.
    let user: UserId
    /// This device.
    let device: DeviceId
    /// The account's store key.
    let key: AccountKey
    /// The peer.
    let peer: UserId

    /// The constant IDs.
    static func make() throws(StoreFailure) -> BenchIdentity {
        try BenchInvariant.lifted("bench identifiers") { () throws(IdentifierError) in
            BenchIdentity(
                user: try UserId("@me:bench.example"), device: try DeviceId("BENCHDEVICE"),
                key: try AccountKey("00000000000000000000000000000e2e"), peer: try UserId("@bob:bench.example"))
        }
    }

    /// The binding login writes for this account, with fixed identifiers: no custody check runs in a benchmark.
    func binding() throws(StoreFailure) -> NewIdentityBinding {
        do {
            return NewIdentityBinding(
                storeID: try StoreID(bytes: Array(repeating: 1, count: 16)), userId: user, deviceId: device,
                hostUUID: try HostUUID(bytes: Array(repeating: 2, count: 16)), keyCheck: try KeyCheck(bytes: Array(repeating: 3, count: 32)),
                bootSession: try BootSessionUUID(bytes: Array(repeating: 4, count: 16)), build: BuildIdentity.buildNumber)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "bench identity binding: \(error)"))
        }
    }
}

/// Sets `identity_binding.device_since`, whose writer is DC's sync engine (the first committed batch), which a
/// benchmark of the decryption service does not run.
private enum BenchDeviceSince: StoreStatement {
    /// The update.
    case set

    /// Milliseconds.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString { "UPDATE identity_binding SET device_since = ? WHERE id = 1" }

    /// `account`.
    var module: SchemaModuleID { .account }
}
