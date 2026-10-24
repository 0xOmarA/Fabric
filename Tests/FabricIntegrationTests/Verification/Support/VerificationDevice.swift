import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestDoubles
import FabricWork
import Foundation
import Synchronization

/// One Fabric device with W7.3's trust and verification against a real homeserver: the E2EE core kinds plus
/// `e2ee.uploadSignatures`, the verification service fed by `CryptoIngest`'s consumer, the secret-answering job,
/// a homeserver clock that follows every response's `Date` and measures the time since on a test clock (so a test
/// moves the homeserver's time past a flow's deadline at once), and a test-side `/sync` that applies the head
/// sections in one transaction, as DC's batch applier will (backbone 2.2 steps 2 and 3). `GatedSendKind` stands in
/// for DC's room send, so a test sees a verification release the sends an identity change blocked (EI 1.18).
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
    /// The continuous clock the homeserver clock measures elapsed time on, which the test moves.
    let continuous: TestClock
    /// The request sender every kind and the test sync use.
    let sender: any RequestSender
    /// The room recipients the release of policy-blocked sends reads (EI 1.18), which a test sets.
    let rooms: RoomRecipientsBoard
    /// The last applied `next_batch`.
    private let position = Mutex<SyncToken?>(nil)

    /// A device from its parts.
    private init(
        own: OwnDevice, store: E2EEStore, kinds: IntentKindRegistry, ingest: CryptoIngest, service: VerificationService,
        answers: AnswerSecretRequestsJob, creator: IntentCreator, clock: ObservedHomeserverClock, continuous: TestClock, sender: any RequestSender,
        rooms: RoomRecipientsBoard
    ) {
        self.own = own
        self.store = store
        self.kinds = kinds
        self.ingest = ingest
        self.service = service
        self.answers = answers
        self.creator = creator
        self.clock = clock
        self.continuous = continuous
        self.sender = sender
        self.rooms = rooms
    }

    /// A device of `account` sending through `sender`, with its Olm account created and its keys uploaded.
    static func create(user: UserId, device: DeviceId, account: AccountKey, sender: any RequestSender) async throws -> VerificationDevice {
        let own = OwnDevice(user: user, device: device, account: account)
        let store = try await E2EEStore.create(account: account)
        let custody = ImmediateCustody()
        let continuous = TestClock()
        let clock = ObservedHomeserverClock(continuous: continuous)
        var kinds = IntentKindRegistry()
        try kinds.register(UploadKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(QueryKeysKind(device: own, sender: sender))
        try kinds.register(ClaimKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(SendToDeviceKind(device: own, sender: sender, custody: custody))
        try kinds.register(RepairChannelKind(device: own, sender: sender, custody: custody, tracker: DeviceTracker(creator: IntentCreator(kinds: kinds))))
        try kinds.register(GatedSendKind())
        let rooms = RoomRecipientsBoard()
        let encryption = EncryptionContext(device: own, facts: rooms, homeserverClock: clock)
        let reporting = VerificationService(
            device: own, creator: IntentCreator(kinds: kinds), clock: clock, room: UnavailableRoomTransport(),
            release: BlockedSendRelease(context: encryption, kinds: kinds))
        try kinds.register(UploadSignaturesKind(device: own, sender: sender, flows: reporting, creator: IntentCreator(kinds: kinds)))
        let creator = IntentCreator(kinds: kinds)
        let service = VerificationService(
            device: own, creator: creator, clock: clock, room: UnavailableRoomTransport(), release: BlockedSendRelease(context: encryption, kinds: kinds))
        let consumer = VerificationToDeviceConsumer(service: service, receipt: SecretReceipt(device: own, creator: creator))
        let created = VerificationDevice(
            own: own, store: store, kinds: kinds, ingest: CryptoIngest(device: own, creator: creator, sources: .detached, consumers: [consumer]),
            service: service, answers: AnswerSecretRequestsJob(device: own, creator: creator), creator: creator, clock: clock, continuous: continuous, sender: sender,
            rooms: rooms)
        let keys = KeyMaintenance(creator: creator)
        _ = try await store.write { txn throws(StoreFailure) in try keys.createAccount(for: own, in: &txn) }
        try await created.settle()
        return created
    }

    /// Runs the intent engine until no E2EE intent is pending, then stops it.
    func settle(timeout: Duration = .seconds(90)) async throws {
        let engine = IntentEngine(
            writer: store.writer, readers: store.readers, feed: store.feed, kinds: kinds, conditions: AlwaysOnline(), jitter: .none)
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

    /// Syncs once (a long poll of `wait`, zero by default) and applies the response's to-device events and key
    /// metadata in one transaction; returns what the to-device step did.
    @discardableResult
    func sync(wait: Duration = .zero) async throws -> ToDeviceSummary {
        let since = position.withLock { $0 }
        let issuedAt = try await store.commitSeq()
        let received = try await sender.send(
            Sync(since: since, serverTimeout: since == nil ? .zero : wait, profile: .standard), scope: own.scope,
            options: SendOptions(priority: .userInitiated, trace: TraceID.random()))
        guard case .memory(let bytes) = received.value.body else {
            throw E2EEDeviceError.spilledSync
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
        return summary
    }

    /// Syncs (long polls of two seconds, which return as soon as an event arrives) and settles until `condition`
    /// holds for the store, at most `rounds` times.
    func syncUntil(
        _ what: String, rounds: Int = 20, _ condition: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Bool
    ) async throws {
        for round in 0..<rounds {
            try await sync(wait: round == 0 ? .zero : .seconds(2))
            try await settle()
            if try await store.read(condition) {
                return
            }
        }
        throw DeadlineError.passed(what)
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

    /// Runs a service call in one write.
    @discardableResult
    func write<Value: Sendable>(_ body: @escaping @Sendable (VerificationService, inout WriteTransaction) throws(StoreFailure) -> Value) async throws
        -> Value
    {
        let service = self.service
        return try await store.write { txn throws(StoreFailure) in try body(service, &txn) }
    }

    /// Runs `body` while the owner's deadline timer runs on this device, then stops the timer.
    func withDeadlines<Value: Sendable>(_ body: @Sendable () async throws -> Value) async throws -> Value {
        try await VerificationDeadlines(service: service, writer: store.writer, readers: store.readers, feed: store.feed, continuous: continuous)
            .running(body)
    }

    /// Answers the open secret requests as the job drain would, chunk by chunk.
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

    /// Plants held cross-signing private keys from their unpadded Base64 seeds, as if this device had bootstrapped
    /// or restored them (test setup for the verifier side).
    func plantPrivateKeys(_ seeds: [PrivateKeyUsage: String]) async throws {
        var materials: [(PrivateKeyUsage, PrivateKeyMaterial, [UInt8])] = []
        for (usage, seed) in seeds {
            let secret = try ConstantTime.decodeBase64(seed)
            let material = try PrivateKeyMaterial(secret)
            materials.append((usage, material, try Ed25519PrivateKey(seed: secret).publicKey.bytes))
        }
        let planted = materials
        try await store.write { txn throws(StoreFailure) in
            for (usage, material, publicKey) in planted {
                try PrivateKeyStore.store(material, as: usage, publicKey: publicKey, source: .generatedHere, in: &txn)
            }
        }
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
            throw DeadlineError.passed("a response carrying the homeserver's time")
        }
        return now
    }
}
