import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratch
import FabricWork
import Foundation
import Synchronization

/// One Fabric device with the E2EE core, the backup, export and history kinds and jobs of W8.3, against a real
/// homeserver: its store, an intent engine run on demand, a job drain run on demand, and a test-side `/sync`
/// that applies each response's head sections to the ingest in one transaction, as DC's batch applier will.
///
/// The decryption sources are detached except for the key backup's status, so waiting events stay marked and
/// backup reasons come from `KeyBackupStatus`; history bundles reach `RoomKeyBundleConsumer`, whose joins a
/// test records through `joins`.
final class BackupDevice: Sendable {
    /// The device.
    let own: OwnDevice
    /// Its store.
    let store: E2EEStore
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// Creates intents in test transactions.
    let creator: IntentCreator
    /// The ingest.
    let ingest: CryptoIngest
    /// The registered jobs.
    let jobs: DeferredJobRegistry
    /// The request sender every kind, job and the test sync use.
    let sender: any RequestSender
    /// The homeserver clock fed by every sync.
    let clock: ObservedHomeserverClock
    /// The joins DC would report.
    let joins: RecordedJoins
    /// The user's key export requests.
    let exports: KeyTransfers<KeyExportRequest, KeyExportOutcome>
    /// The user's key import requests.
    let imports: KeyTransfers<KeyImportRequest, KeyImportOutcome>
    /// The last applied `next_batch`.
    private let position = Mutex<SyncToken?>(nil)

    /// A device from its parts.
    private init(parts: BackupDeviceParts) {
        own = parts.own
        store = parts.store
        kinds = parts.kinds
        creator = parts.creator
        ingest = parts.ingest
        jobs = parts.jobs
        sender = parts.sender
        clock = parts.clock
        joins = parts.joins
        exports = parts.exports
        imports = parts.imports
    }

    /// A device of `account` sending through `sender`, reading history visibility from `facts`, with its Olm
    /// account created and its first key upload queued.
    static func create(
        user: UserId, device: DeviceId, account: AccountKey, sender: any RequestSender, facts: any RoomFactsSource = SharedHistoryFacts()
    ) async throws -> BackupDevice {
        let own = OwnDevice(user: user, device: device, account: account)
        let store = try await E2EEStore.create(account: account)
        let custody = ImmediateCustody()
        let clock = ObservedHomeserverClock(continuous: ContinuousClock())
        let joins = RecordedJoins()
        var kinds = IntentKindRegistry()
        try kinds.register(UploadKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(QueryKeysKind(device: own, sender: sender))
        try kinds.register(ClaimKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(SendToDeviceKind(device: own, sender: sender, custody: custody))
        try kinds.register(RequestKeyKind(device: own, sender: sender, custody: custody))
        try kinds.register(ReadBackupVersionKind(device: own, sender: sender))
        try kinds.register(RepairChannelKind(device: own, sender: sender, custody: custody, tracker: DeviceTracker(creator: IntentCreator(kinds: kinds))))
        let base = IntentCreator(kinds: kinds)
        let sources = DecryptionSources(
            events: DecryptionSources.detached.events, membership: DecryptionSources.detached.membership,
            relevance: DecryptionSources.detached.relevance, backup: KeyBackupStatus())
        let ingest = CryptoIngest(device: own, creator: base, sources: sources, consumers: [RoomKeyBundleConsumer(clock: clock, joins: joins)])
        try kinds.register(BackupFetchKind(device: own, sender: sender, decryption: ingest.decryption))
        try kinds.register(
            ShareHistoryKind(
                device: own, sender: sender, facts: facts, staging: try TestScratch.newFolder(named: "staging"), readers: store.readers,
                decryption: ingest.decryption, creator: base))
        let creator = IntentCreator(kinds: kinds)
        let exports = KeyTransfers<KeyExportRequest, KeyExportOutcome>()
        let imports = KeyTransfers<KeyImportRequest, KeyImportOutcome>()
        var jobs = DeferredJobRegistry()
        try jobs.register(BackupUploadJob(device: own, sender: sender, creator: creator))
        try jobs.register(BackupRestoreJob(device: own, sender: sender, decryption: ingest.decryption, creator: creator))
        try jobs.register(
            ImportBundleJob(
                device: own, media: AuthenticatedBundleMedia(sender: sender, scope: own.scope),
                decryption: ingest.decryption))
        try jobs.register(ExportKeysJob(exports: exports, rounds: 1_000))
        try jobs.register(ImportKeysJob(imports: imports, decryption: ingest.decryption))
        let created = BackupDevice(
            parts: BackupDeviceParts(
                own: own, store: store, kinds: kinds, creator: creator, ingest: ingest, jobs: jobs, sender: sender, clock: clock, joins: joins,
                exports: exports, imports: imports))
        let keys = KeyMaintenance(creator: creator)
        _ = try await store.write { txn throws(StoreFailure) in try keys.createAccount(for: own, in: &txn) }
        return created
    }

    /// Runs the intent engine until no E2EE intent is live, then stops it.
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

    /// A drain of this device's jobs in the app role, as one process would run it.
    func drain() -> JobDrain {
        JobDrain(writer: store.writer, readers: store.readers, jobs: jobs, role: .app, jitter: .none)
    }

    /// Runs one drain until every job is drained or waiting.
    @discardableResult
    func drainJobs() async throws -> DrainReport {
        try await drain().drainAvailable()
    }

    /// Syncs once with `timeout=0` and applies the response's to-device events and key metadata in one
    /// transaction, feeding the homeserver clock with its `Date`.
    @discardableResult
    func sync() async throws -> ToDeviceSummary {
        let since = position.withLock { $0 }
        let issuedAt = try await store.commitSeq()
        let received = try await sender.send(
            Sync(since: since, serverTimeout: .zero, profile: .standard), scope: own.scope,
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

    /// Follows `users`' device lists and settles the queries.
    func track(_ users: [UserId]) async throws {
        let tracker = DeviceTracker(creator: creator)
        try await store.write { txn throws(StoreFailure) in
            try tracker.track(users, in: &txn)
            try tracker.markDirty(users, in: &txn)
        }
        try await settle()
    }

    /// The device's identity and signing keys.
    func keys() async throws -> DeviceKeyPair {
        try await store.read { txn throws(StoreFailure) in
            guard case .found(let account) = try OlmAccountStore.account(in: txn) else {
                throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "no account"))
            }
            return DeviceKeyPair(curve25519: account.secrets.identityKey.publicKey, ed25519: account.secrets.signingKey.publicKey)
        }
    }

    /// The backup state as the store holds it.
    func backupState() async throws -> BackupState {
        try await store.read { txn throws(StoreFailure) in try BackupStateStore.current(in: txn) }
    }

    /// How many sessions the current backup generation does not hold.
    func eligibleCount() async throws -> Int64 {
        try await store.read { txn throws(StoreFailure) in
            try BackupEligibility.count(generation: try BackupStateStore.current(in: txn).generation, in: txn)
        }
    }
}

/// The parts of a device, gathered so the initialiser takes one value.
private struct BackupDeviceParts {
    /// The device.
    let own: OwnDevice
    /// Its store.
    let store: E2EEStore
    /// The kinds.
    let kinds: IntentKindRegistry
    /// The creator over every kind.
    let creator: IntentCreator
    /// The ingest.
    let ingest: CryptoIngest
    /// The jobs.
    let jobs: DeferredJobRegistry
    /// The sender.
    let sender: any RequestSender
    /// The homeserver clock.
    let clock: ObservedHomeserverClock
    /// The joins.
    let joins: RecordedJoins
    /// The export requests.
    let exports: KeyTransfers<KeyExportRequest, KeyExportOutcome>
    /// The import requests.
    let imports: KeyTransfers<KeyImportRequest, KeyImportOutcome>
}

/// The joins DC would report, recorded by the test.
final class RecordedJoins: OwnJoinSource {
    /// The latest join per room.
    private let joins = Mutex<[RoomId: OwnJoin]>([:])

    /// An empty record.
    init() {}

    /// Records that this account joined `room` from `inviter`'s invite at `at`.
    func record(_ room: RoomId, inviter: UserId, at: ServerInstant) {
        joins.withLock { $0[room] = OwnJoin(inviter: inviter, at: at) }
    }

    /// The recorded join of `room`.
    func latestJoin(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<OwnJoin> {
        joins.withLock { $0[room] }.map { .known($0) } ?? .confirmedAbsent
    }
}

/// Room facts of rooms whose history visibility is `shared`, the only fact a history share reads; the others
/// are not known, which no backup or history path asks for.
struct SharedHistoryFacts: RoomFactsSource {
    /// Not known.
    func encryption(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomEncryptionFact { .unknown }
    /// Not known.
    func encryption(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RoomEncryptionFact { .unknown }
    /// Not known.
    func recipients(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<ShareRecipients> {
        .unknown(.notYetLoaded)
    }
    /// `shared`.
    func historyVisibility(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<HistoryVisibility> {
        .known(.shared)
    }
    /// Not known.
    func ownMembership(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<OwnRoomMembership> {
        .unknown(.notYetLoaded)
    }
}

/// The bundle media of a test device that has no transfer sender: the authenticated download read through its request
/// sender, as the account's locator of a v1.11 member gives it.
struct AuthenticatedBundleMedia: BundleMedia {
    /// The request sender.
    let sender: any RequestSender
    /// The device's scope.
    let scope: RequestScope

    /// The bytes of `uri`.
    func ciphertext(of uri: MxcUri, trace: TraceID) async throws(NetworkFailure) -> [UInt8] {
        let received = try await sender.read(
            GetContentAuthed(serverName: uri.server, mediaId: uri.mediaId), scope: scope,
            options: ReadOptions(base: SendOptions(priority: .visible, trace: trace)))
        do {
            return try ResponseDecoding.bytes(of: received.value.body)
        } catch {
            throw .localFault(.unclassifiedTransportOutcome)
        }
    }
}
