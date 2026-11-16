import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestDoubles
import FabricTestTime
import FabricWork
import Foundation
import Synchronization

/// One Fabric device with W7.3's trust and verification: the E2EE core kinds plus `e2ee.uploadSignatures`, the
/// verification service fed by `CryptoIngest`'s consumer and told of every `/keys/query` answer the engine records (as
/// the account's composition wires it), the secret-answering job, a homeserver clock that follows
/// every response's `Date` and measures the time since on the test's manual clock (so a test moves the homeserver's
/// time past a flow's deadline at once), and a test-side `/sync` that applies the head sections in one transaction, as
/// DC's batch applier does (backbone 2.2 steps 2 and 3). `GatedSendKind` stands in for DC's room send, so a test sees a
/// verification release the sends an identity change blocked (EI 1.18).
///
/// One intent engine runs for the device's life as a tracked task of the manual source, so `settle()` returns once
/// every intent the last stimulus set in motion has finished or reached a wait (a backoff on the clock, a parked
/// prompt): a retry waits until the test advances the clock, and no request waits on real time. On a real server a
/// request on the wire is a wait the clock's activity does not see, so there `settle()` also waits for every live
/// E2EE intent to end (`VerificationServer.remote`).
final class VerificationDevice: Sendable {
    /// The device.
    let own: OwnDevice
    /// Its store.
    let store: E2EEStore
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// The ingest with the verification consumer.
    let ingest: CryptoIngest
    /// The service under test.
    let service: VerificationService
    /// The secret-answering job.
    let answers: AnswerSecretRequestsJob
    /// Creates intents in test transactions.
    let creator: IntentCreator
    /// The homeserver clock fed by every response.
    let clock: ObservedHomeserverClock
    /// The clocks every component of the device runs on, which the test moves.
    let time: ManualTimeSource
    /// The request sender every kind and the test sync use.
    let sender: any RequestSender
    /// The room recipients the release of policy-blocked sends reads (EI 1.18), which a test sets.
    let rooms: RoomRecipientsBoard
    /// Where the device's requests go, which decides what settling waits for.
    private let server: VerificationServer
    /// The engine that runs the device's intents.
    private let engine: IntentEngine
    /// The last applied `next_batch`.
    private let position = Mutex<SyncToken?>(nil)

    /// A device from its parts.
    private init(
        own: OwnDevice, store: E2EEStore, kinds: IntentKindRegistry, ingest: CryptoIngest, service: VerificationService,
        answers: AnswerSecretRequestsJob, creator: IntentCreator, clock: ObservedHomeserverClock, time: ManualTimeSource, sender: any RequestSender,
        server: VerificationServer, rooms: RoomRecipientsBoard
    ) {
        self.own = own
        self.store = store
        self.kinds = kinds
        self.ingest = ingest
        self.service = service
        self.answers = answers
        self.creator = creator
        self.clock = clock
        self.time = time
        self.sender = sender
        self.server = server
        self.rooms = rooms
        engine = IntentEngine(
            writer: store.writer, readers: store.readers, feed: store.feed, kinds: kinds, conditions: AlwaysOnline(), time: time.timeSource, jitter: .none)
    }

    /// A device of `account` sending through `sender` on `time` to `server`, with its Olm account created and its keys
    /// uploaded.
    static func create(
        user: UserId, device: DeviceId, account: AccountKey, sender: any RequestSender, time: ManualTimeSource, server: VerificationServer
    ) async throws -> VerificationDevice {
        let own = OwnDevice(user: user, device: device, account: account)
        let store = try await E2EEStore.create(account: account)
        let clock = ObservedHomeserverClock(continuous: time.continuous)
        let rooms = RoomRecipientsBoard()
        let encryption = EncryptionContext(
            device: own, facts: rooms, policy: FixedSharingPolicy(.crossSignedOrIdentityless), homeserverClock: clock, time: time.timeSource)
        let parts = KindParts(own: own, sender: sender, custody: ImmediateCustody(), encryption: encryption, clock: clock, readers: store.readers)
        let complete = try parts.kinds(registry: IntentKindRegistry(), flows: parts.service(over: IntentKindRegistry()))
        let creator = IntentCreator(kinds: complete)
        let service = parts.service(over: complete)
        let kinds = try parts.kinds(registry: complete, flows: service)
        let consumer = VerificationToDeviceConsumer(service: service, receipt: SecretReceipt(device: own, creator: creator))
        let created = VerificationDevice(
            own: own, store: store, kinds: kinds, ingest: CryptoIngest(device: own, creator: creator, sources: .detached, consumers: [consumer]),
            service: service, answers: AnswerSecretRequestsJob(device: own, creator: creator), creator: creator, clock: clock, time: time, sender: sender,
            server: server, rooms: rooms)
        let keys = KeyMaintenance(creator: creator)
        _ = try await store.write { txn throws(StoreFailure) in try keys.createAccount(for: own, in: &txn) }
        try await created.settle()
        return created
    }

    /// Returns once the device's engine and every other task on its clocks have finished or reached a wait (backbone
    /// 3.7): the intents the last stimulus created have run as far as they can without the clock moving. With a remote
    /// server it then waits for each live E2EE intent to end, oldest first, and settles again, until none is live.
    func settle() async throws {
        try await quiesce()
        guard case .remote = server else {
            return
        }
        while let next = try await store.read({ txn throws(StoreFailure) in try txn.query(LiveIntentProbe.live, NoBindings()) }).first {
            if case .engineStopped = await engine.handle(for: next.id).outcome() {
                throw VerificationDeviceError.intentUnfinished(next.kind)
            }
            try await quiesce()
        }
    }

    /// Runs the engine until its clocks' activity is quiescent.
    private func quiesce() async throws {
        if case .stopped(let stop) = try await engine.runUntilQuiescent() {
            throw VerificationDeviceError.engineStopped(stop)
        }
    }

    /// Stops the device's engine; call it when the scenario ends.
    func stop() async {
        await engine.stop()
    }

    /// Syncs once (no long poll) and applies the response's to-device events and key metadata in one transaction, then
    /// settles; returns what the to-device step did.
    @discardableResult
    func sync() async throws -> ToDeviceSummary {
        let since = position.withLock { $0 }
        let issuedAt = try await store.commitSeq()
        let received = try await sender.send(
            Sync(since: since, serverTimeout: .zero, profile: .standard), scope: own.scope, options: SendOptions(priority: .userInitiated, trace: TraceID.random()))
        guard case .memory(let bytes) = received.value.body else {
            throw VerificationDeviceError.spilledSync
        }
        if case .known(let date) = received.serverDate {
            clock.observe(date)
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
        try await settle()
        return summary
    }

    /// Follows `users`' device lists and fetches them.
    func track(_ users: [UserId]) async throws {
        let tracker = DeviceTracker(creator: creator)
        try await store.write { txn throws(StoreFailure) in
            try tracker.track(users, in: &txn)
            try tracker.markDirty(users, in: &txn)
        }
        try await settle()
    }

    /// The flow `id`.
    func flow(_ id: FlowID) async throws -> FlowSummary? {
        let reader = VerificationFlowReader(device: own)
        return try await store.read { txn throws(StoreFailure) in try reader.flow(id, in: txn) }
    }

    /// The phase of flow `id`.
    func phase(_ id: FlowID) async throws -> VerificationPhase? {
        try await flow(id)?.phase
    }

    /// Every flow.
    func flows() async throws -> [FlowSummary] {
        let reader = VerificationFlowReader(device: own)
        return try await store.read { txn throws(StoreFailure) in try reader.flows(in: txn) }
    }

    /// The open requests waiting for the user.
    func requestedFlows() async throws -> [RequestedFlow] {
        let reader = VerificationFlowReader(device: own)
        return try await store.read { txn throws(StoreFailure) in try reader.requestedFlows(in: txn) }
    }

    /// Runs a service call in one write, then settles.
    @discardableResult
    func write<Value: Sendable>(_ body: @escaping @Sendable (VerificationService, inout WriteTransaction) throws(StoreFailure) -> Value) async throws
        -> Value
    {
        let service = self.service
        let value = try await store.write { txn throws(StoreFailure) in try body(service, &txn) }
        try await settle()
        return value
    }

    /// Runs `body` while the owner's deadline timer runs on this device's clocks as a tracked task, first parked after
    /// its first pass; then cancels the timer and rethrows any failure of its run.
    func withDeadlines<Value: Sendable>(_ body: @Sendable () async throws -> Value) async throws -> Value {
        let deadlines = VerificationDeadlines(service: service, writer: store.writer, readers: store.readers, feed: store.feed, time: time.timeSource)
        let timer = time.activity.root("test.verificationDeadlines") { () async -> Result<Void, StoreFailure> in
            do throws(StoreFailure) {
                try await deadlines.run()
                return .success(())
            } catch {
                return .failure(error)
            }
        }
        await time.settle()
        let value: Value
        do {
            value = try await body()
        } catch {
            timer.cancel()
            _ = await timer.value
            throw error
        }
        timer.cancel()
        try await timer.value.get()
        return value
    }

    /// Answers the open secret requests as the job drain would, chunk by chunk, then settles.
    func answerSecretRequests() async throws {
        let job = answers
        while case .chunk(let plan) = try await store.read({ txn throws(StoreFailure) in try job.prepareChunk(txn) }) {
            let output = try await job.compute(plan)
            let outcome = try await store.write { txn throws(StoreFailure) in try job.commit(output, in: &txn) }
            guard case .progressed = outcome else {
                break
            }
        }
        try await settle()
    }

    /// Holds `keys`' private parts as if this device had bootstrapped or restored them (the verifier side's setup).
    func plantPrivateKeys(_ keys: [PlantedKey]) async throws {
        var materials: [PlantedMaterial] = []
        for key in keys {
            materials.append(PlantedMaterial(usage: key.usage, material: try PrivateKeyMaterial(key.key.seed), publicKey: key.key.publicKey.bytes))
        }
        let planted = materials
        try await store.write { txn throws(StoreFailure) in
            for key in planted {
                try PrivateKeyStore.store(key.material, as: key.usage, publicKey: key.publicKey, source: .generatedHere, in: &txn)
            }
        }
        try await settle()
    }

    /// The Ed25519 key of this device.
    func deviceKey() async throws -> Ed25519PublicKey {
        try await store.read { txn throws(StoreFailure) in
            guard case .found(let account) = try OlmAccountStore.account(in: txn) else {
                throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "no account"))
            }
            return account.secrets.signingKey.publicKey
        }
    }

    /// The homeserver's time now.
    func now() throws -> ServerInstant {
        guard case .known(let now) = clock.now() else {
            throw VerificationDeviceError.homeserverTimeUnknown
        }
        return now
    }
}

/// What a device's kinds and verification service are built from. The registry is assembled twice, as the account's
/// composition does (`OwnerAssembly`): a first pass registers every kind to obtain the complete registry the creators
/// need, and the second builds every kind over creators of that registry, with the second pass's service as the flows
/// `e2ee.uploadSignatures` reports to and the `DeviceListAnswers` `e2ee.queryKeys` tells, so an answer the engine records
/// releases the steps a flow holds for the peer device's keys.
private struct KindParts {
    /// The device.
    let own: OwnDevice
    /// The request sender every kind uses.
    let sender: any RequestSender
    /// The custody the key kinds wait on.
    let custody: ImmediateCustody
    /// The encryption context the release of policy-blocked sends reads.
    let encryption: EncryptionContext
    /// The homeserver clock fed by every response.
    let clock: ObservedHomeserverClock
    /// The store's readers, on which the to-device kind reads its recipients' trust.
    let readers: ReaderPool

    /// The verification service creating intents of `registry`.
    func service(over registry: IntentKindRegistry) -> VerificationService {
        VerificationService(
            device: own, creator: IntentCreator(kinds: registry), clock: clock, room: UnavailableRoomTransport(),
            release: BlockedSendRelease(context: encryption, kinds: registry))
    }

    /// Every kind of the device, creating intents of `registry`, with `flows` as the signature kind's flows and the query
    /// kind's answers.
    func kinds(registry: IntentKindRegistry, flows: VerificationService) throws -> IntentKindRegistry {
        let creator = IntentCreator(kinds: registry)
        var kinds = IntentKindRegistry()
        try kinds.register(UploadKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(QueryKeysKind(device: own, sender: sender, changes: .serverChanges, answers: flows))
        try kinds.register(ClaimKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(SendToDeviceKind(device: own, sender: sender, custody: custody, readers: readers))
        try kinds.register(RepairChannelKind(device: own, sender: sender, custody: custody, tracker: DeviceTracker(creator: creator)))
        try kinds.register(GatedSendKind())
        try kinds.register(UploadSignaturesKind(device: own, sender: sender, flows: flows, creator: creator))
        return kinds
    }
}

/// A private key a test plants on the device.
struct PlantedKey: Sendable {
    /// Which key it is.
    let usage: PrivateKeyUsage
    /// The key.
    let key: Ed25519PrivateKey
}

/// A planted key ready to store.
private struct PlantedMaterial: Sendable {
    /// Which key it is.
    let usage: PrivateKeyUsage
    /// Its secret.
    let material: PrivateKeyMaterial
    /// Its public key.
    let publicKey: [UInt8]
}

/// Where a verification device's requests go.
enum VerificationServer: Sendable {
    /// An in-memory server answering at once (`ToDeviceRelay`): an answered request leaves no wait behind, so the clocks'
    /// quiescence is the end of the work.
    case inProcess
    /// A real server: a request on the wire is invisible to the clocks' activity, so settling also waits for the live
    /// intents to end.
    case remote
}

/// Why a verification device could not go on.
enum VerificationDeviceError: Error {
    /// The intent engine ended.
    case engineStopped(EngineStop)
    /// The engine stopped before this live intent ended.
    case intentUnfinished(String)
    /// A `/sync` answer was spilled to disk, which the test sync does not read.
    case spilledSync
    /// No response has carried the homeserver's time yet.
    case homeserverTimeUnknown
}
