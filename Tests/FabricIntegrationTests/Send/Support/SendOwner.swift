import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNet
import FabricRichText
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricWork
import Foundation

/// One ownership of Alice's store with the send pipeline wired as the account runtime will wire it (DC 12,
/// backbone 10.3): DC's projections, the sync engine's kinds, EI's kinds with the encryption service, EI's
/// verification flows over DC's in-room transport (EI 1.24), the shared-document edits, the typing and presence kinds with their
/// handlers (DC 12.1), the send kinds and their
/// command handlers, and the inbox with its submitter and importer. The engines run in `running(_:)`; leaving it stops them the way a killed process stops, so whatever
/// step was in flight never records.
struct SendOwner: Sendable {
    /// The fixture.
    let fixture: EngineFixture
    /// The fenced writer.
    let writer: FencedWriter
    /// Reader snapshots.
    let readers: ReaderPool
    /// The change feed.
    let feed: ChangeFeed
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// EI's ingest.
    let crypto: CryptoIngest
    /// EI's verification flows, sending in-room events through `VerificationRoomSends`.
    let verification: VerificationService
    /// Alice's device.
    let own: OwnDevice
    /// The test's controls, shared by every owner of the test.
    let setup: SendSetup
    /// The inbox submitter.
    let submitter: InboxCommandSubmitter
    /// The importer.
    let importer: CommandImporter
    /// The inbox.
    let inbox: InboxWriter
    /// The account's staging folder.
    let staging: URL

    /// Acquires ownership as the app and builds the owner, writing the identity binding and Alice's Olm account
    /// the first time.
    static func acquire(_ fixture: EngineFixture, setup: SendSetup) async throws -> SendOwner {
        let lease = try await FileLeaseAcquirer(modules: fixture.modules).acquire(fixture.store, as: .app, wait: .immediate)
        let owner = try await make(fixture: fixture, lease: lease, setup: setup)
        try await owner.prepareIdentity()
        return owner
    }

    /// Builds the owner's parts over `lease`.
    private static func make(fixture: EngineFixture, lease: consuming OwnershipLease, setup: SendSetup) async throws -> SendOwner {
        let net = fixture.net
        let me = net.alice.userID
        let own = OwnDevice(user: me, device: net.alice.deviceID, account: net.account)
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "spoiler, hidden", quote: "quote", codeBlock: "code block", listItem: "list item")
        let projections: [any Projection] = [
            RelationsIndex(ownUser: me, plaintext: DecryptedRelationPlaintext()),
            RoomSummary(ownUser: me, plaintext: DecryptedRelationPlaintext(), previewWords: words),
            UnreadCounts(account: me, plaintext: DecryptedRelationPlaintext()), RoomListOrder(), SpaceGraph(),
        ]
        let feed = ChangeFeed()
        ScenarioAudit.register(store: fixture.store, sealing: fixture.keys, projections: projections)
        let writer = try FencedWriter(store: fixture.store, lease: lease, registry: try ProjectionRegistry(projections), sealing: fixture.keys, feed: feed)
        let readers = try ReaderPool(store: fixture.store, connections: ReaderCount(3), profile: .host, sealing: fixture.keys)
        let sender = setup.sender
        let custody = setup.custody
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
        let encryptionContext = EncryptionContext(device: own, facts: DCRoomFacts(account: me), policy: FixedSharingPolicy(.crossSignedOrIdentityless), homeserverClock: LocalHomeserverClock(), time: .system)
        try kinds.register(CompleteSharesKind(context: encryptionContext, creator: IntentCreator(kinds: kinds)))
        let editor = SharedDocumentEditor(account: me, accountKey: net.account, sender: sender)
        try kinds.register(SharedDocumentEditKind<UserDocuments>(editor: editor))
        try kinds.register(SharedDocumentEditKind<IdentityDocuments>(editor: editor))
        try kinds.register(PublishTypingKind(account: me, accountKey: net.account, sender: sender))
        try kinds.register(PublishPresenceKind(account: me, accountKey: net.account, sender: sender))
        let staging = fixture.store.paths.staging
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let encryption = EncryptionService(context: encryptionContext, creator: IntentCreator(kinds: kinds))
        let context: (VerificationService) -> SendContext = { verification in
            SendContext(
                device: own, sender: sender, transfers: net.coordinator, facts: DCRoomFacts(account: me), encryption: encryption,
                verification: verification, custody: custody, readers: readers, feed: feed, staging: staging, temporary: setup.temporary,
                uploadLimit: FixedUploadLimit(limit: setup.uploadLimit), versions: ServerAskedVersions(sender: sender, scope: own.scope),
                homeserverClock: LocalHomeserverClock(), time: .system)
        }
        var complete = kinds
        try SendPipeline(context: context(Self.unwired(own, kinds: kinds, encryption: encryptionContext))).register(into: &complete)
        let creator = IntentCreator(kinds: complete)
        let verification = VerificationService(
            device: own, creator: creator, clock: LocalHomeserverClock(), room: VerificationRoomSends(account: me, creator: creator),
            release: BlockedSendRelease(context: encryptionContext, kinds: complete))
        let pipeline = SendPipeline(context: context(verification))
        try pipeline.register(into: &kinds)
        var handlers = CommandHandlerRegistry()
        try pipeline.register(into: &handlers, kinds: kinds)
        try OwnEphemeralImport(kinds: kinds).register(into: &handlers)
        let inbox = try await InboxWriter.open(fixture.store.paths, profile: ConnectionProfile(.app), sealing: fixture.keys, modules: .inbox)
        let submitter = InboxCommandSubmitter(inbox: inbox, account: net.account, role: .app, signals: SendQuietSignals(), localImports: ImportTrigger())
        let sources = DecryptionSources(events: StoredEncryptedEvents(), membership: VisibleMembershipAtEvent(), relevance: NotifyingRelevance(), backup: NoKeyBackup())
        return SendOwner(
            fixture: fixture, writer: writer, readers: readers, feed: feed, kinds: kinds,
            crypto: CryptoIngest(device: own, creator: IntentCreator(kinds: kinds), sources: sources), verification: verification, own: own,
            setup: setup, submitter: submitter,
            importer: CommandImporter(inbox: inbox, writer: writer, handlers: handlers, time: .system), inbox: inbox, staging: staging)
    }

    /// The verification flows of the first registration pass, which only completes the registry the real flows'
    /// creator needs (as the account runtime's assembly does in two passes).
    private static func unwired(_ own: OwnDevice, kinds: IntentKindRegistry, encryption: EncryptionContext) -> VerificationService {
        VerificationService(
            device: own, creator: IntentCreator(kinds: kinds), clock: LocalHomeserverClock(), room: UnavailableRoomTransport(),
            release: BlockedSendRelease(context: encryption, kinds: kinds))
    }

    /// Writes the identity binding and Alice's Olm account the first time the store is owned.
    private func prepareIdentity() async throws {
        let own = self.own
        let creator = IntentCreator(kinds: kinds)
        try await write { txn throws(StoreFailure) in
            guard try txn.query(SendBindingProbe.any, NoBindings()).isEmpty else {
                return
            }
            try txn.execute(TestBinding.insert, NoBindings(), effect: .bookkeeping)
            _ = try KeyMaintenance(creator: creator).createAccount(for: own, in: &txn)
        }
    }

    /// Runs the intent engine and the sync engine while `body` runs, then stops both as a killed process stops:
    /// nothing in flight records.
    func running<Value: Sendable>(sync: SyncMode = .on, _ body: @Sendable (SendRun) async throws -> Value) async throws -> Value {
        let engine = IntentEngine(writer: writer, readers: readers, feed: feed, kinds: kinds, conditions: setup.conditions, time: .system, jitter: .none)
        let engineTask = Task { try await engine.run() }
        let stop = SyncStopSwitch()
        let syncTask: Task<SyncStopReason, any Error>? =
            switch sync {
            case .on: Task { () async throws -> SyncStopReason in try await SyncEngine(parts: parts(), stop: stop).run() }
            case .off: nil
            }
        let run = SendRun(owner: self, engine: engine, engineTask: engineTask)
        let result: Result<Value, any Error>
        do {
            result = .success(try await body(run))
        } catch {
            result = .failure(error)
        }
        engineTask.cancel()
        stop.request(.terminating)
        _ = await engineTask.result
        if let syncTask {
            _ = await syncTask.result
        }
        return try result.get()
    }

    /// The sync engine's parts over this owner.
    private func parts() -> SyncEngineParts {
        SyncEngineParts(
            store: fixture.store, writer: writer, readers: readers, sender: setup.sender, bytes: CoordinatorBytes(coordinator: fixture.net.coordinator),
            crypto: crypto, verification: verification, kinds: kinds, user: fixture.alice, role: .app, time: .system, observer: SilentSyncObserver(),
            ephemeral: EphemeralState(), jitter: .none)
    }

    /// Submits `send` as the UI does (echo first, then the inbox) and imports it as the owner does.
    @discardableResult
    func submit(_ send: SendRoomEventCommand) async throws -> TransactionId {
        _ = try await SendSubmitter(submitter: submitter, submissions: setup.submissions).submit(send, origin: .ui)
        _ = try await importer.importPending()
        return send.transaction
    }

    /// Submits a command of another kind on `lane` and imports it; returns the intent it becomes.
    @discardableResult
    func submit<Payload: CommandPayload>(_ payload: Payload, lane: Lane, origin: CommandOrigin = .ui) async throws -> IntentID {
        let command = try Command(payload, lane: lane, origin: origin)
        _ = try await submitter.submit(command)
        _ = try await importer.importPending()
        return IntentID(command.id)
    }

    /// The repository over this owner.
    var repository: OutgoingRepository {
        OutgoingRepository(readers: readers, submissions: setup.submissions, inbox: .inbox(inbox))
    }

    /// The outgoing row of `transaction`.
    func outgoing(_ transaction: TransactionId) async throws -> OutgoingLookup {
        try await read { snapshot throws(StoreFailure) in try OutgoingRows.record(of: transaction, in: snapshot) }
    }

    /// The decoded payload of a send intent.
    func sendPayload(_ intent: IntentID) async throws -> IntentPayloadLookup<SendRoomEventPayload> {
        try await read { snapshot throws(StoreFailure) in try IntentRecords.payload(of: intent, as: SendRoomEventKind.self, in: snapshot) }
    }

    /// The header of an intent.
    func intent(_ intent: IntentID) async throws -> IntentLookup<IntentHeader> {
        try await read { snapshot throws(StoreFailure) in try IntentRecords.header(of: intent, in: snapshot) }
    }

    /// Runs the intent engine until no live intent of `prefix` is left.
    func settle(prefix: String, timeout: Duration = .seconds(90)) async throws {
        try await running(sync: .off) { _ in
            try await eventually("every \(prefix) intent settles", timeout: timeout) {
                try await read { snapshot throws(StoreFailure) in try snapshot.query(LiveIntentsOfKind.live, prefix + "%") }.isEmpty
            }
        }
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

/// What a test controls across the owners of one store: the recording sender, the custody mirror, the path, the
/// server's upload limit, the in-memory echoes and the temporary plaintext folder.
struct SendSetup: Sendable {
    /// The coordinator behind the recorder.
    let sender: SendRecorder
    /// The custody mirror.
    let custody: ControlledCustody
    /// The engine's path.
    let conditions: SwitchedConditions
    /// The server's upload limit.
    let uploadLimit: UploadLimit
    /// This process's echoes.
    let submissions: OutgoingSubmissions
    /// Where decrypt-for-upload writes.
    let temporary: TemporaryPlaintextRoot

    /// The controls of `fixture` with a writable mirror, a satisfied path and an unknown upload limit.
    init(_ fixture: EngineFixture, uploadLimit: UploadLimit = .unknown, temporary: URL) {
        sender = SendRecorder(base: fixture.net.coordinator)
        custody = ControlledCustody()
        conditions = SwitchedConditions()
        self.uploadLimit = uploadLimit
        submissions = OutgoingSubmissions()
        self.temporary = TemporaryPlaintextRoot(url: temporary)
    }
}

/// Whether the sync engine runs beside the intent engine.
enum SyncMode: Sendable {
    /// It runs.
    case on
    /// Only the intent engine runs.
    case off
}

/// The engines of one `running(_:)` scope.
struct SendRun: Sendable {
    /// The owner.
    let owner: SendOwner
    /// The intent engine.
    let engine: IntentEngine
    /// Its task, which ends by itself when the engine loses ownership (a crash point).
    let engineTask: Task<Void, any Error>

    /// Waits until the intent engine stopped by itself (an armed crash point ends the run as a lost lease does).
    func engineStopped(timeout: Duration = .seconds(60)) async throws {
        let task = engineTask
        _ = try await Deadline.await(timeout, "the intent engine stops") { await task.result }
    }
}

/// Whether the identity binding exists.
private enum SendBindingProbe: StoreQuery {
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
