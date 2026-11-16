import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricNotify
import FabricRichText
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestTime
import FabricVoIP
import FabricWork
import Foundation

/// The send tests' owner of Alice's store (`SendOwner`: DC's projections, the sync engine's kinds, EI's kinds with
/// the encryption service, the send pipeline and its command handlers, EI's `e2ee.pin` handler, the inbox) with PN's ledger and its alert
/// sources registered after DC's projections, over the ledger's store (`LedgerEngine`: DC's modules, `account`,
/// `e2ee`, `voip`, `notify`). A reply typed into a notification is then imported, parked and sent exactly as the
/// account runtime does it, and the alert sources see each intent change in the transaction that records it. Like
/// `SendOwner`, every component runs on the fixture's clocks and reads the homeserver's time from the answers'
/// `Date` headers (`ServerDateSender`), never from this Mac's clock.
enum ReplyOwner {
    /// Acquires `fixture`'s store as the app and builds the owner; the first acquisition writes the identity binding
    /// and Alice's Olm account, and the owner's homeserver clock observes the server's time
    /// (`SendOwner.observeServerTime()`).
    static func acquire(_ fixture: EngineFixture, setup: SendSetup) async throws -> SendOwner {
        let lease = try await FileLeaseAcquirer(modules: fixture.modules).acquire(fixture.store, as: .app, wait: .immediate)
        let owner = try await make(fixture: fixture, lease: lease, setup: setup)
        let own = owner.own
        let creator = IntentCreator(kinds: owner.kinds)
        try await owner.write { txn throws(StoreFailure) in
            guard try txn.query(ReplyBindingProbe.any, NoBindings()).isEmpty else {
                return
            }
            try txn.execute(TestBinding.insert, NoBindings(), effect: .bookkeeping)
            _ = try KeyMaintenance(creator: creator).createAccount(for: own, in: &txn)
        }
        try await owner.observeServerTime()
        return owner
    }

    /// The owner's parts, as `SendOwner` builds them, with the ledger and the alert sources among the projections.
    private static func make(fixture: EngineFixture, lease: consuming OwnershipLease, setup: SendSetup) async throws -> SendOwner {
        let net = fixture.net
        let me = net.alice.userID
        let own = OwnDevice(user: me, device: net.alice.deviceID, account: net.account)
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "spoiler, hidden", quote: "quote", codeBlock: "code block", listItem: "list item")
        let ledger = NotificationLedger(
            configuration: LedgerConfiguration(
                account: me, accountKey: net.account, plaintext: DecryptedRelationPlaintext(), authenticity: StoredMessageAuthenticity(device: own),
                homeserverClock: UnknownHomeserverClock(), vocabulary: words))
        let projections: [any Projection] = [
            RelationsIndex(ownUser: me, plaintext: DecryptedRelationPlaintext()),
            RoomSummary(ownUser: me, plaintext: DecryptedRelationPlaintext(), previewWords: words),
            UnreadCounts(account: me, plaintext: DecryptedRelationPlaintext()), RoomListOrder(), SpaceGraph(),
            CallStateProjection(ownUser: me, plaintext: NoDecryptedCallPayloads()), ledger, NotificationAlertSources(ledger: ledger, device: own),
        ]
        let feed = ChangeFeed()
        ScenarioAudit.register(store: fixture.store, sealing: fixture.keys, projections: projections)
        let writer = try FencedWriter(store: fixture.store, lease: lease, registry: try ProjectionRegistry(projections), sealing: fixture.keys, feed: feed)
        let readers = try ReaderPool(store: fixture.store, connections: ReaderCount(3), profile: .host, sealing: fixture.keys)
        let time = net.clocks.timeSource
        let sender = ServerDateSender(base: setup.sender, time: net.clocks)
        let custody = setup.custody
        var kinds = IntentKindRegistry()
        let steps = StateSnapshotSteps(sender: sender, account: net.account, readers: readers, paths: fixture.store.paths, ingest: RoomStateIngest(account: me))
        try kinds.register(RepairRoomKind(steps: steps, account: me, projections: projections))
        try kinds.register(RefreshRoomStateKind(steps: steps))
        try kinds.register(ResolveSendersKind(sender: sender, account: net.account))
        try kinds.register(UploadKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(QueryKeysKind(device: own, sender: sender))
        try kinds.register(ClaimKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(SendToDeviceKind(device: own, sender: sender, custody: custody, readers: readers))
        try kinds.register(RequestKeyKind(device: own, sender: sender, custody: custody))
        try kinds.register(RepairChannelKind(device: own, sender: sender, custody: custody, tracker: DeviceTracker(creator: IntentCreator(kinds: kinds))))
        let encryptionContext = EncryptionContext(device: own, facts: DataCoreRoomFacts(account: me), policy: FixedSharingPolicy(.crossSignedOrIdentityless), homeserverClock: sender.clock, time: time)
        try kinds.register(CompleteSharesKind(context: encryptionContext, creator: IntentCreator(kinds: kinds)))
        let editor = SharedDocumentEditor(account: me, accountKey: net.account, sender: sender)
        try kinds.register(SharedDocumentEditKind<UserDocuments>(editor: editor))
        try kinds.register(SharedDocumentEditKind<IdentityDocuments>(editor: editor))
        let staging = fixture.store.paths.staging
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let verification = VerificationService(
            device: own, creator: IntentCreator(kinds: kinds), clock: sender.clock, room: UnavailableRoomTransport(),
            release: BlockedSendRelease(context: encryptionContext, kinds: kinds))
        let context = SendContext(
            device: own, sender: sender, transfers: net.coordinator, facts: DataCoreRoomFacts(account: me),
            encryption: EncryptionService(context: encryptionContext, creator: IntentCreator(kinds: kinds)),
            verification: verification,
            custody: custody, readers: readers,
            feed: feed, staging: staging, temporary: setup.temporary, uploadLimit: FixedUploadLimit(limit: setup.uploadLimit),
            versions: ServerAskedVersions(sender: sender, scope: own.scope), homeserverClock: sender.clock, time: time)
        let pipeline = SendPipeline(context: context)
        try pipeline.register(into: &kinds)
        var handlers = CommandHandlerRegistry()
        try pipeline.register(into: &handlers, kinds: kinds)
        try handlers.register(PinCommandHandler(release: BlockedSendRelease(context: encryptionContext, kinds: kinds)))
        let inbox = try await InboxWriter.open(fixture.store.paths, profile: ConnectionProfile(.app), sealing: fixture.keys, modules: .inbox)
        let submitter = InboxCommandSubmitter(inbox: inbox, account: net.account, role: .app, signals: SendQuietSignals(), localImports: ImportTrigger())
        let sources = DecryptionSources(events: StoredEncryptedEvents(), membership: VisibleMembershipAtEvent(), relevance: NotifyingRelevance(), backup: NoKeyBackup())
        return SendOwner(
            fixture: fixture, writer: writer, readers: readers, feed: feed, kinds: kinds,
            crypto: CryptoIngest(device: own, creator: IntentCreator(kinds: kinds), sources: sources), verification: verification, own: own,
            setup: setup, sender: sender, submitter: submitter,
            importer: CommandImporter(inbox: inbox, writer: writer, handlers: handlers, time: time), inbox: inbox, staging: staging)
    }
}

/// Whether the identity binding exists.
private enum ReplyBindingProbe: StoreQuery {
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
