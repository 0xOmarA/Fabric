import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNotify
import FabricProtocol
import FabricRichText
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratch
import FabricTestTime
import FabricVoIP
import FabricWork
import Foundation
import Synchronization

/// One Fabric device of alice with W7.3's verification and PN's ledger with its alert sources on top: the store
/// holds DC's modules, `account`, `e2ee`, `voip` and `notify`, and the writer runs DC's projections, the call state,
/// `NotificationLedger` and `NotificationAlertSources`, so the `trust` mark of every flow write reaches the alert
/// sources in the flow's own transaction. A test-side `/sync` applies the head sections in one transaction, as
/// DC's batch applier does (backbone 2.2 steps 2 and 3), and the homeserver clock follows every response's `Date`.
final class AlertDevice: Sendable {
    /// The device.
    let own: OwnDevice
    /// Its store.
    let store: E2EEStore
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// The ingest with the verification consumer.
    let ingest: CryptoIngest
    /// The verification service.
    let service: VerificationService
    /// The homeserver clock fed by every response.
    let clock: ObservedHomeserverClock
    /// The request sender every kind and the test sync use.
    let sender: any RequestSender
    /// The last applied `next_batch`.
    private let position = Mutex<SyncToken?>(nil)

    /// A device from its parts.
    private init(
        own: OwnDevice, store: E2EEStore, kinds: IntentKindRegistry, ingest: CryptoIngest, service: VerificationService, clock: ObservedHomeserverClock,
        sender: any RequestSender
    ) {
        self.own = own
        self.store = store
        self.kinds = kinds
        self.ingest = ingest
        self.service = service
        self.clock = clock
        self.sender = sender
    }

    /// A device of `account` sending through `sender`, with its Olm account created and its keys uploaded.
    static func create(user: UserId, device: DeviceId, account: AccountKey, sender: any RequestSender) async throws -> AlertDevice {
        let own = OwnDevice(user: user, device: device, account: account)
        let clock = ObservedHomeserverClock(continuous: TestClock())
        let store = try await Self.store(own: own, clock: clock)
        let custody = ImmediateCustody()
        var kinds = IntentKindRegistry()
        try kinds.register(UploadKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(QueryKeysKind(device: own, sender: sender))
        try kinds.register(ClaimKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(SendToDeviceKind(device: own, sender: sender, custody: custody))
        try kinds.register(RepairChannelKind(device: own, sender: sender, custody: custody, tracker: DeviceTracker(creator: IntentCreator(kinds: kinds))))
        let encryption = EncryptionContext(device: own, facts: DCRoomFacts(account: user), policy: FixedSharingPolicy(.crossSignedOrIdentityless), homeserverClock: clock, time: .system)
        let reporting = VerificationService(
            device: own, creator: IntentCreator(kinds: kinds), clock: clock, room: UnavailableRoomTransport(),
            release: BlockedSendRelease(context: encryption, kinds: kinds))
        try kinds.register(UploadSignaturesKind(device: own, sender: sender, flows: reporting, creator: IntentCreator(kinds: kinds)))
        let creator = IntentCreator(kinds: kinds)
        let service = VerificationService(
            device: own, creator: creator, clock: clock, room: UnavailableRoomTransport(), release: BlockedSendRelease(context: encryption, kinds: kinds))
        let consumer = VerificationToDeviceConsumer(service: service, receipt: SecretReceipt(device: own, creator: creator))
        let created = AlertDevice(
            own: own, store: store, kinds: kinds, ingest: CryptoIngest(device: own, creator: creator, sources: .detached, consumers: [consumer]),
            service: service, clock: clock, sender: sender)
        let keys = KeyMaintenance(creator: creator)
        _ = try await store.write { txn throws(StoreFailure) in try keys.createAccount(for: own, in: &txn) }
        try await created.settle()
        return created
    }

    /// The account store with the ledger's modules and projections, acquired as the app, with its identity binding.
    private static func store(own: OwnDevice, clock: ObservedHomeserverClock) async throws -> E2EEStore {
        let location = StoreLocation(root: FabricPaths(root: try TestScratch.newFolder(named: "alerts")), account: own.account)
        let modules = try SchemaModuleSet.accountStore(
            AccountSchema.dataCoreModules + [AccountModule.self, E2EEModule.self, VoIPModule.self, NotifyModule.self])
        _ = try AccountStoreFile.create(location, modules: modules, creator: .app)
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "spoiler, hidden", quote: "quote", codeBlock: "code block", listItem: "list item")
        let ledger = NotificationLedger(
            configuration: LedgerConfiguration(
                account: own.user, accountKey: own.account, plaintext: DecryptedRelationPlaintext(), authenticity: StoredMessageAuthenticity(device: own),
                homeserverClock: LedgerHomeserverClock(clock: clock),
                vocabulary: words))
        let projections: [any Projection] = [
            RelationsIndex(ownUser: own.user, plaintext: DecryptedRelationPlaintext()),
            RoomSummary(ownUser: own.user, plaintext: DecryptedRelationPlaintext(), previewWords: words),
            UnreadCounts(account: own.user, plaintext: DecryptedRelationPlaintext()), CallStateProjection(ownUser: own.user, plaintext: NoDecryptedCallPayloads()),
            ledger, NotificationAlertSources(ledger: ledger, device: own),
        ]
        let keys = TestSealingKey()
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(location, as: .app, wait: .immediate)
        let feed = ChangeFeed()
        ScenarioAudit.register(store: location, sealing: keys, projections: projections)
        let writer = try FencedWriter(store: location, lease: lease, registry: try ProjectionRegistry(projections), sealing: keys, feed: feed)
        let readers = try ReaderPool(store: location, connections: ReaderCount(2), profile: .host, sealing: keys)
        let store = E2EEStore(location: location, writer: writer, readers: readers, feed: feed)
        try await store.write { txn throws(StoreFailure) in try txn.execute(TestBinding.insert, NoBindings(), effect: .bookkeeping) }
        return store
    }

    /// Runs the intent engine until no E2EE intent is pending, then stops it.
    func settle(timeout: Duration = .seconds(90)) async throws {
        let engine = IntentEngine(
            writer: store.writer, readers: store.readers, feed: store.feed, kinds: kinds, conditions: AlwaysOnline(), time: .system, jitter: .none)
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

    /// Syncs once (a long poll of `wait`) and applies the response's to-device events and key metadata in one
    /// transaction.
    func sync(wait: Duration = .zero) async throws {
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
        _ = try await store.write { txn throws(StoreFailure) in
            let summary = try ingest.applyToDevice(head.toDevice, context: context, in: &txn)
            try ingest.applyKeyMetadata(head.keyMetadata, context: context, in: &txn)
            return summary
        }
        position.withLock { $0 = head.nextBatch }
    }

    /// Syncs (two-second long polls) and settles until flow `id` is in a phase `matches` accepts.
    func waitForPhase(_ id: FlowID, _ what: String, rounds: Int = 20, _ matches: @escaping @Sendable (VerificationPhase) -> Bool) async throws {
        let reader = VerificationFlowReader(device: own)
        for round in 0..<rounds {
            try await sync(wait: round == 0 ? .zero : .seconds(2))
            try await settle()
            let phase = try await store.read { txn throws(StoreFailure) in try reader.flow(id, in: txn)?.phase }
            if let phase, matches(phase) {
                return
            }
        }
        throw DeadlineError.passed(what)
    }

    /// Follows `users`' device lists and fetches them.
    func track(_ users: [UserId]) async throws {
        let tracker = DeviceTracker(creator: IntentCreator(kinds: kinds))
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

    /// Runs a service call in one write.
    func perform(_ action: VerificationAction, on flow: FlowID) async throws {
        let service = self.service
        try await store.write { txn throws(StoreFailure) in try service.perform(action, on: flow, in: &txn) }
    }

    /// The homeserver's time now.
    func now() throws -> ServerInstant {
        guard case .known(let now) = clock.now() else {
            throw DeadlineError.passed("a response carrying the homeserver's time")
        }
        return now
    }

    /// The alert of `key` as the ledger stores it: its row and every presented row of its generations, with the
    /// request each live row carries.
    func alert(_ key: AlertKey) async throws -> StoredAlert {
        try await store.read { snapshot throws(StoreFailure) in try StoredAlert.read(key, in: snapshot) }
    }
}

/// The ledger's homeserver clock over EI's observed one, as the runtime adapts its server clock estimate (backbone 3.7).
struct LedgerHomeserverClock: FabricNotify.HomeserverClock {
    /// The clock fed by every response's `Date`.
    let clock: ObservedHomeserverClock

    /// The homeserver's time now.
    var now: Knowledge<ServerInstant> {
        clock.now()
    }
}

/// One alert as the ledger stores it.
struct StoredAlert: Sendable, Equatable {
    /// The alert row, absent when none was ever raised.
    let row: LedgerAlert?
    /// The row's `expires_at` (verification requests only), in homeserver milliseconds.
    let expiresAt: Int64?
    /// The presented rows of every generation, by decision, with the request of each live one.
    let presented: [PresentedAlert]

    /// Reads the alert of `key` in `snapshot`.
    static func read(_ key: AlertKey, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> StoredAlert {
        let digest = AlertKeyDigest(of: key)
        var presented: [PresentedAlert] = []
        for row in try LedgerInspection.presented(in: snapshot) {
            guard case .alert(_, let found, _)? = try? row.identifier.parts.subject, found == digest else {
                continue
            }
            presented.append(PresentedAlert(state: row.state, request: try LedgerInspection.request(of: row, in: snapshot)))
        }
        let expiresAt = try snapshot.query(AlertExpiryProbe.byKey, key.bytes).first?.value
        return StoredAlert(row: try LedgerInspection.alert(key, in: snapshot), expiresAt: expiresAt, presented: presented)
    }
}

/// One presented row of an alert.
struct PresentedAlert: Sendable, Equatable {
    /// Its state.
    let state: PresentedState
    /// The request it carries while the operating system should show it.
    let request: PresentationRequest?
}

/// Reads an alert row's expiry, which the inspection does not show.
enum AlertExpiryProbe: StoreQuery {
    /// By key.
    case byKey

    /// The key bytes.
    typealias Bindings = [UInt8]
    /// The expiry.
    typealias Row = AlertExpiryRow

    /// The SQL.
    var sql: StaticString { "SELECT expires_at FROM notify_alert WHERE alert_key = ?1" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// One alert row's expiry, `NULL` for kinds without one.
struct AlertExpiryRow: Sendable, SQLRowDecodable {
    /// The expiry in homeserver milliseconds.
    let value: Int64?

    /// Decodes the column.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        value = try row.optionalInt64(0)
    }
}
