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

/// One ownership of Alice's store wired as the account runtime will wire it for the room-administration tests (DC
/// 12, backbone 10.3): DC's projections, the sync engine's kinds, EI's kinds with the encryption service, the
/// shared-document edits, the send kinds, the room-administration kinds and their command handlers, and the inbox
/// with its submitter and importer. The engines run in `running(_:)`; leaving it stops them the way a killed
/// process stops, so whatever step was in flight never records.
struct AdminOwner: Sendable {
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
    static func acquire(_ fixture: EngineFixture, setup: SendSetup) async throws -> AdminOwner {
        let lease = try await FileLeaseAcquirer(modules: fixture.modules).acquire(fixture.store, as: .app, wait: .immediate)
        let owner = try await make(fixture: fixture, lease: lease, setup: setup)
        try await owner.prepareIdentity()
        return owner
    }

    /// Builds the owner's parts over `lease`.
    private static func make(fixture: EngineFixture, lease: consuming OwnershipLease, setup: SendSetup) async throws -> AdminOwner {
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
        let staging = fixture.store.paths.staging
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let context = SendContext(
            device: own, sender: sender, transfers: net.coordinator, facts: DCRoomFacts(account: me),
            encryption: EncryptionService(context: encryptionContext, creator: IntentCreator(kinds: kinds)),
            verification: VerificationService(
                device: own, creator: IntentCreator(kinds: kinds), clock: LocalHomeserverClock(), room: UnavailableRoomTransport(),
                release: BlockedSendRelease(context: encryptionContext, kinds: kinds)),
            custody: custody, readers: readers,
            feed: feed, staging: staging, temporary: setup.temporary, uploadLimit: FixedUploadLimit(limit: setup.uploadLimit),
            versions: ServerAskedVersions(sender: sender, scope: own.scope), homeserverClock: LocalHomeserverClock(), time: .system)
        let pipeline = SendPipeline(context: context)
        try pipeline.register(into: &kinds)
        let administration = RoomAdminPipeline(
            context: RoomAdminContext(
                device: own, sender: sender, readers: readers, feed: feed, time: .system,
                identity: .session(try FixedIdentityAccess(server: "https://identity.example.org", token: "idtoken"))))
        try administration.register(into: &kinds)
        var handlers = CommandHandlerRegistry()
        try pipeline.register(into: &handlers, kinds: kinds)
        try SharedDocumentImport(kinds: kinds).register(into: &handlers)
        try administration.register(into: &handlers, kinds: kinds)
        let inbox = try await InboxWriter.open(fixture.store.paths, profile: ConnectionProfile(.app), sealing: fixture.keys, modules: .inbox)
        let submitter = InboxCommandSubmitter(inbox: inbox, account: net.account, role: .app, signals: SendQuietSignals(), localImports: ImportTrigger())
        let sources = DecryptionSources(events: StoredEncryptedEvents(), membership: VisibleMembershipAtEvent(), relevance: NotifyingRelevance(), backup: NoKeyBackup())
        return AdminOwner(
            fixture: fixture, writer: writer, readers: readers, feed: feed, kinds: kinds,
            crypto: CryptoIngest(device: own, creator: IntentCreator(kinds: kinds), sources: sources), own: own, setup: setup, submitter: submitter,
            importer: CommandImporter(inbox: inbox, writer: writer, handlers: handlers, time: .system), inbox: inbox, staging: staging)
    }

    /// Writes the identity binding and Alice's Olm account the first time the store is owned.
    private func prepareIdentity() async throws {
        let own = self.own
        let creator = IntentCreator(kinds: kinds)
        try await write { txn throws(StoreFailure) in
            guard try txn.query(AdminBindingProbe.any, NoBindings()).isEmpty else {
                return
            }
            try txn.execute(TestBinding.insert, NoBindings(), effect: .bookkeeping)
            _ = try KeyMaintenance(creator: creator).createAccount(for: own, in: &txn)
        }
    }

    /// Runs the intent engine and the sync engine while `body` runs, then stops both as a killed process stops:
    /// nothing in flight records.
    func running<Value: Sendable>(sync: SyncMode = .on, _ body: @Sendable (AdminRun) async throws -> Value) async throws -> Value {
        let engine = IntentEngine(writer: writer, readers: readers, feed: feed, kinds: kinds, conditions: setup.conditions, time: .system, jitter: .none)
        let engineTask = Task { try await engine.run() }
        let stop = SyncStopSwitch()
        let syncTask: Task<SyncStopReason, any Error>? =
            switch sync {
            case .on: Task { () async throws -> SyncStopReason in try await SyncEngine(parts: parts(), stop: stop).run() }
            case .off: nil
            }
        let run = AdminRun(owner: self, engine: engine, engineTask: engineTask)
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
            crypto: crypto, verification: unwiredVerification(),
            kinds: kinds, user: fixture.alice, role: .app, time: .system, observer: SilentSyncObserver(), ephemeral: EphemeralState(), jitter: .none)
    }

    /// Verification flows whose room events go nowhere: the directory tests never verify in a room.
    private func unwiredVerification() -> VerificationService {
        let context = EncryptionContext(device: own, facts: DCRoomFacts(account: fixture.alice), policy: FixedSharingPolicy(.crossSignedOrIdentityless), homeserverClock: LocalHomeserverClock(), time: .system)
        return VerificationService(
            device: own, creator: IntentCreator(kinds: kinds), clock: LocalHomeserverClock(), room: UnavailableRoomTransport(),
            release: BlockedSendRelease(context: context, kinds: kinds))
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

/// The engines of one `running(_:)` scope.
struct AdminRun: Sendable {
    /// The owner.
    let owner: AdminOwner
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
private enum AdminBindingProbe: StoreQuery {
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

/// Reads and waits of the room-administration tests.
extension AdminOwner {
    /// Syncs until the store shows Alice joined to every room of `rooms`.
    func awaitJoin(_ rooms: RoomId...) async throws {
        try await running { _ in
            try await eventually("Alice's joins are observed", timeout: .seconds(60)) {
                try await read { snapshot throws(StoreFailure) in
                    for room in rooms where try EngineProbes.ownMembership(of: room, snapshot) != 1 {
                        return false
                    }
                    return true
                }
            }
        }
    }

    /// Waits until `intent` settled and returns how: the store is polled rather than the engine's handle, so a
    /// test that times out stops its engines instead of waiting on a handle that resolves only when they stop.
    func settled(_ intent: IntentID, _ what: String, timeout: Duration = .seconds(60)) async throws -> IntentSettlement {
        try await eventuallyFinds(what, timeout: timeout) { () async throws -> IntentSettlement? in
            switch try await self.intent(intent) {
            case .noRow: return .gone
            case .found(let header):
                switch header.state {
                case .succeeded: return .succeeded
                case .failed: return .failed
                case .parked: return .parked
                case .cancelled: return .gone
                case .pending, .awaitingObservation: return nil
                }
            }
        }
    }

    /// How `intent` settled, read now and again after each commit of the owner's writer: no clock and no deadline, so a
    /// loaded machine slows the wait instead of failing it (docs/TESTING.md); the commit that settles the intent is the
    /// one that wakes it.
    func settledOnCommits(_ intent: IntentID) async throws -> IntentSettlement {
        let settled = await CommitWait.until(feed: feed) { () async -> IntentSettlement? in
            switch try? await self.intent(intent) {
            case .none: return nil
            case .noRow: return .gone
            case .found(let header):
                switch header.state {
                case .succeeded: return .succeeded
                case .failed: return .failed
                case .parked: return .parked
                case .cancelled: return .gone
                case .pending, .awaitingObservation: return nil
                }
            }
        }
        guard let settled else {
            throw HarnessFailure.malformed(what: "the intent's settlement", reason: "the wait was cancelled or the feed ended first")
        }
        return settled
    }

    /// Why `intent` ended as it did, `nil` when its row is gone.
    func terminalReason(of intent: IntentID) async throws -> ReasonColumn<TerminalReason>? {
        guard case .found(let header) = try await self.intent(intent) else {
            return nil
        }
        return header.terminalReason
    }
}
