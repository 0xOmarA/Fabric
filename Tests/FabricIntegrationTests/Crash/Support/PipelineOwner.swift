import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricNotify
import FabricRichText
import FabricStore
import FabricStrings
import FabricSync
import FabricTestDoubles
import FabricTestServer
import FabricTestStore
import FabricTestTime
import FabricVoIP
import FabricWork
import Foundation

/// One owner of the notification pipeline of PN-S4 in one crash-world incarnation: the account store with DC's,
/// EI's, ES's and PN's modules, a `SyncEngine` over a `MemoryHomeserver`, DC's projections with the notification
/// ledger, and the poster (`PresentationReconciler` over a `RecordingPresenter` of the shared notification center in
/// the world's root), every clock the incarnation's own `ManualTimeSource` (docs/TESTING.md "Crash injection"). Its
/// `PipelineWiring` decides which intent kinds it registers besides DC's applier's: C10's owner adds EI's outbound
/// kinds and the send pipeline, and runs them (`EffectsOwner`).
///
/// Each incarnation is a process: it acquires the store, prepares its reconciler before its first batch (PN 1.8.3, the
/// inherited set), runs its engine from the stored position and its passes, and releases the writer when it ends.
/// The center's journal lives under the root, so a kill's clone holds every add the center recorded up to that
/// instant, as the system's notification center keeps a dead process's adds; receipts are stamped by one manual
/// machine clock shared by every incarnation (`MachineClock.manual`), so a successor's first response keeps the
/// observation window, as the machine's continuous clock keeps it across a real kill (backbone 2.3).
///
/// ```swift
/// let owner = try await PipelineOwner.open(root, answering: [.initial, .s0])
/// process.onEnd { await owner.release() }
/// try await owner.sync(until: .s1)
/// try await owner.passesUntilQuiet()
/// ```
struct PipelineOwner: Sendable {
    /// The account's user.
    static let me = try! UserId("@me:example.org")
    /// The other member of every room.
    static let bob = try! UserId("@bob:example.org")
    /// The account's key.
    static let account = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// The boot session of every incarnation's receipts.
    static let bootSession: [UInt8] = Array(repeating: 7, count: 16)
    /// The center's journal under the root.
    static let centerFile = "notification-center.jsonl"

    /// The store.
    let store: StoreLocation
    /// The writer.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// The poster.
    let reconciler: PresentationReconciler
    /// The center of the root.
    let center: SharedNotificationCenter
    /// The homeserver of this incarnation, answering `/sync` from the script.
    let server: MemoryHomeserver
    /// The engine's parts.
    let parts: SyncEngineParts
    /// Every clock of the incarnation.
    let time: ManualTimeSource
    /// The command handlers the wiring registered (none for `.ingest`).
    let handlers: CommandHandlerRegistry
    /// The writer's change feed.
    let feed: ChangeFeed

    /// The account store's modules; FabricAccount's holds the identity binding an Olm account's custody watermark
    /// advances in.
    static func modules() throws -> SchemaModuleSet {
        try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [AccountModule.self, E2EEModule.self, VoIPModule.self, NotifyModule.self])
    }

    /// Creates the account store under `root`, from the process's template.
    static func createStore(at root: URL) async throws {
        _ = try await StoreTemplates.createAccountStore(location(root), modules: try modules(), creator: .app)
    }

    /// The store under `root`.
    static func location(_ root: URL) -> StoreLocation {
        StoreLocation(root: FabricPaths(root: root), account: account)
    }

    /// The center of `root`.
    static func center(in root: URL) -> SharedNotificationCenter {
        SharedNotificationCenter(file: root.appending(path: centerFile))
    }

    /// Acquires the store under `root` and builds the owner, its engine's parts and its poster; the script's server
    /// answers the `/sync` requests from the positions in `answering` on arrival and parks the others. The caller
    /// releases the owner (an incarnation's end action). The reconciler is prepared before anything else runs, as the
    /// runtime prepares it before its first batch.
    static func open(_ root: URL, answering: Set<SyncScript.Token>) async throws -> PipelineOwner {
        try await open(root, route: SyncScript.route(answering: answering), device: try DeviceId("PIPELINE"), budget: pipelineBudget)
    }

    /// PN-S4's budget: two rooms and 100 events per segment, so response A takes two segments.
    static var pipelineBudget: SegmentBudget {
        get throws {
            try SegmentBudget(toDeviceEvents: 100, rooms: 2, events: 100, bytes: 128 * 1_024, partEvents: 500, partBytes: 512 * 1_024, receiptGroup: 500)
        }
    }

    /// Acquires the store under `root` and builds the owner of the account's device `device`, its engine's parts
    /// segmenting by `budget` and its poster; `route` answers the engine's `/sync` requests (and parks what it does not
    /// answer). The caller releases the owner. The reconciler is prepared before anything else runs.
    static func open(_ root: URL, route: MemoryRoute, device: DeviceId, budget: SegmentBudget) async throws -> PipelineOwner {
        try await open(root, routes: [route], device: device, budget: budget, wiring: .ingest)
    }

    /// Acquires the store under `root` and builds the owner of the account's device `device` with the kinds and
    /// handlers `wiring` registers, its engine's parts segmenting by `budget` and its poster; `routes` answer the
    /// requests, in order (and the server parks what none answers). The caller releases the owner. The reconciler is
    /// prepared before anything else runs.
    static func open(_ root: URL, routes: [MemoryRoute], device: DeviceId, budget: SegmentBudget, wiring: PipelineWiring) async throws
        -> PipelineOwner
    {
        let store = location(root)
        let modules = try modules()
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: ManualTimeSource())
        for route in routes {
            server.addRoute(route)
        }
        let sender = wiring.sender(over: server.sender(time: time.timeSource))
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "spoiler, hidden", quote: "quote", codeBlock: "code block", listItem: "list item")
        let ledger = NotificationLedger(
            configuration: LedgerConfiguration(
                account: me, accountKey: account, plaintext: DecryptedRelationPlaintext(), authenticity: NoMessageAuthenticity(),
                homeserverClock: PosterHomeserverClock(), vocabulary: words))
        let projections: [any Projection] = [
            RelationsIndex(ownUser: me, plaintext: DecryptedRelationPlaintext()),
            RoomSummary(ownUser: me, plaintext: DecryptedRelationPlaintext(), previewWords: words),
            UnreadCounts(account: me, plaintext: DecryptedRelationPlaintext()),
            CallStateProjection(ownUser: me, plaintext: NoDecryptedCallPayloads()), ledger,
        ]
        let keys = PosterKeys()
        let feed = ChangeFeed()
        let writer = try FencedWriter(store: store, lease: lease, registry: try ProjectionRegistry(projections), sealing: keys, feed: feed)
        let readers = try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: keys)
        let own = OwnDevice(user: me, device: device, account: account)
        let ingestKinds = try registeredKinds(sender: sender, readers: readers, store: store, projections: projections, own: own)
        let registrations = try wiring.registrations(
            over: ingestKinds, PipelineWiringParts(own: own, sender: sender, store: store, readers: readers, feed: feed, time: time.timeSource))
        let kinds = registrations.kinds
        let sources = DecryptionSources(
            events: StoredEncryptedEvents(), membership: VisibleMembershipAtEvent(), relevance: NotifyingRelevance(), backup: NoKeyBackup())
        let homeserver = PipelineHomeserverClock()
        let machine = MachineClock.manual(
            epoch: MachineEpoch(nanosecondsSinceBoot: 5_000_000_000, origin: time.timeSource.continuousNow), bootSession: bootSession)
        let parts = SyncEngineParts(
            store: store, writer: writer, readers: readers, sender: sender, bytes: NoResponseBytes(),
            crypto: CryptoIngest(device: own, creator: IntentCreator(kinds: kinds), sources: sources),
            verification: VerificationService(
                device: own, creator: IntentCreator(kinds: kinds), clock: homeserver, room: UnavailableRoomTransport(),
                release: BlockedSendRelease(
                    context: EncryptionContext(
                        device: own, facts: DataCoreRoomFacts(account: me), policy: FixedSharingPolicy(.crossSignedOrIdentityless), homeserverClock: homeserver,
                        time: time.timeSource),
                    kinds: kinds)),
            kinds: kinds, user: me, role: .app, time: time.timeSource, observer: SilentSyncObserver(), jitter: .none, machine: machine,
            budget: budget)
        let center = center(in: root)
        let presenter = RecordingPresenter(center: center, build: BuildStamp(bytes: [1]), label: "owner")
        let authorization = AuthorizationMonitor(presenter: presenter, role: .headless, presence: PosterIdle(), time: time.timeSource, sink: nil)
        let reconciler = PresentationReconciler(
            parts: ReconcilerParts(
                account: account, presenter: presenter, authorization: authorization, ledger: ledger, writer: writer, readers: readers, feed: feed,
                renderer: NotificationTextRenderer(resolver: L10nResolver(translations: [:])), build: BuildStamp(bytes: [1]), list: .shared, poster: .agent, health: nil,
                activity: NoActivityAssertions()),
            time: time.timeSource)
        try await reconciler.prepare()
        return PipelineOwner(
            store: store, writer: writer, readers: readers, reconciler: reconciler, center: center, server: server, parts: parts, time: time,
            handlers: registrations.handlers, feed: feed)
    }

    /// The intent kinds DC's applier creates work through, sending (never run here) to the script's server.
    private static func registeredKinds(
        sender: any RequestSender, readers: ReaderPool, store: StoreLocation, projections: [any Projection], own: OwnDevice
    ) throws -> IntentKindRegistry {
        var kinds = IntentKindRegistry()
        let steps = StateSnapshotSteps(sender: sender, account: account, readers: readers, paths: store.paths, ingest: RoomStateIngest(account: me))
        try kinds.register(RepairRoomKind(steps: steps, account: me, projections: projections))
        try kinds.register(RefreshRoomStateKind(steps: steps))
        try kinds.register(ResolveSendersKind(sender: sender, account: account))
        try kinds.register(VerifyOwnMembershipKind(sender: sender, account: account, user: me, kinds: kinds))
        try kinds.register(QueryKeysKind(device: own, sender: sender))
        let editor = SharedDocumentEditor(account: me, accountKey: account, sender: sender)
        try kinds.register(SharedDocumentEditKind<UserDocuments>(editor: editor))
        try kinds.register(SharedDocumentEditKind<IdentityDocuments>(editor: editor))
        return kinds
    }

    /// Releases ownership.
    func release() async {
        await writer.release()
    }

    /// Starts the engine from the stored position as a task of the incarnation's clock.
    func startEngine() -> PipelineEngine {
        let stop = SyncStopSwitch()
        let engine = SyncEngine(parts: parts, stop: stop)
        let task = time.activity.root("sync.engine") { () async -> Result<SyncStopReason, SyncEngineFailure> in
            do throws(SyncEngineFailure) {
                return .success(try await engine.run())
            } catch {
                return .failure(error)
            }
        }
        return PipelineEngine(stop: stop, task: task, server: server)
    }

    /// Runs the engine from the stored position until its request from `token` arrives (every response before it is
    /// applied, the request parked), then stops it as a terminating process would.
    func sync(until token: SyncScript.Token) async throws {
        try await sync(untilSince: token.since)
    }

    /// Runs the engine from the stored position until its request with `since` arrives (`nil`: the initial sync),
    /// then stops it as a terminating process would.
    func sync(untilSince since: String?) async throws {
        let engine = startEngine()
        try await engine.arrival(since: since)
        try await engine.stop()
    }

    /// Runs regular passes until one adds, removes and records nothing, at most `limit` of them: the reconciler of a
    /// running owner, triggered once per pass instead of by its feed, so the passes and their boundaries are the same on
    /// every run.
    func passesUntilQuiet(limit: Int = 4) async throws {
        for _ in 0..<limit {
            let outcome = try await reconciler.pass()
            guard !outcome.added.isEmpty || outcome.recorded > 0 || !(outcome.plan?.removals.isEmpty ?? true) else {
                return
            }
        }
        throw PipelineFailure.passesDidNotSettle(limit)
    }
}

/// An engine of a `PipelineOwner` running in its incarnation.
struct PipelineEngine: Sendable {
    /// The engine's stop switch.
    let stop: SyncStopSwitch
    /// Its task.
    let task: Task<Result<SyncStopReason, SyncEngineFailure>, Never>
    /// The script's server it requests from.
    let server: MemoryHomeserver

    /// Returns once the engine's request with `since` (`nil`: none) arrived at the server: the `count`-th `/sync` for
    /// growing counts until one carries that `since`. Each arrival resumes the wait; nothing polls. Throws `cancelled`
    /// when the incarnation was killed meanwhile.
    func arrival(since: String?) async throws {
        var count = 1
        while true {
            let wait = await withTaskCancellationHandler {
                await server.awaitRequest(.sync, count: count)
            } onCancel: {
                task.cancel()
            }
            guard case .arrived(let exchange) = wait else {
                throw PipelineFailure.cancelled
            }
            if exchange.request.queryValue("since") == since {
                return
            }
            count += 1
        }
    }

    /// Requests the terminating stop and waits for the engine's end; throws when it ended other than by that stop.
    func stop() async throws {
        stop.request(.terminating)
        let task = self.task
        let end = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard case .success(.terminating) = end else {
            throw PipelineFailure.engineEnded(String(describing: end))
        }
    }
}

/// Why a pipeline step failed.
enum PipelineFailure: Error, Equatable {
    /// The incarnation was killed while the step waited.
    case cancelled
    /// The engine ended otherwise than by the terminating stop (described).
    case engineEnded(String)
    /// Passes kept adding, removing or recording after this many.
    case passesDidNotSettle(Int)
}

/// The homeserver's clock of EI's encryption context: the script's server epoch.
struct PipelineHomeserverClock: FabricE2EE.HomeserverClock {
    /// The server epoch.
    func now() -> Knowledge<ServerInstant> {
        .known(MemoryHomeserver.defaultEpoch)
    }
}
