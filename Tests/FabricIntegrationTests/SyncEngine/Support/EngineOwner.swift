import FabricAPI
import FabricAccount
import FabricRichText
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNet
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestTime
import FabricWork
import Foundation
import Synchronization

/// One ownership of Alice's store: the writer (proof of ownership), readers, change feed, intent kinds, EI's ingest
/// and DC's projections, and the sync engines built over them.
struct EngineOwner: Sendable {
    /// The fixture.
    let fixture: EngineFixture
    /// The fenced writer.
    let writer: FencedWriter
    /// Reader snapshots.
    let readers: ReaderPool
    /// The change feed.
    let feed: ChangeFeed
    /// The registered intent kinds.
    let kinds: IntentKindRegistry
    /// EI's ingest.
    let crypto: CryptoIngest
    /// Alice's device.
    let own: OwnDevice
    /// DC's projections as registered.
    let projections: [any Projection]
    /// The homeserver's time as the owner's sync answers show it (`ServerDateSender`): `parts` feeds it every answer's
    /// `Date`, and the components that read the homeserver's time read it, never this Mac's clock.
    let homeserverClock: ObservedHomeserverClock

    /// Builds the owner's parts over `lease`, with EI asking `relevance` which waiting events would notify and
    /// `membership` whether Alice could see an event when it was sent, and decrypting at most `inline` waiting events
    /// inline per transaction.
    static func make(
        fixture: EngineFixture, lease: consuming OwnershipLease, relevance: any NotificationRelevance, membership: any EventMembershipSource,
        inline: DecryptionBudget = .standard
    ) throws -> EngineOwner {
        let net = fixture.net
        let me = net.alice.userID
        let own = OwnDevice(user: me, device: net.alice.deviceID, account: net.account)
        let projections: [any Projection] = [
            RelationsIndex(ownUser: me, plaintext: DecryptedRelationPlaintext()),
            RoomSummary(
                ownUser: me, plaintext: DecryptedRelationPlaintext(),
                previewWords: ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "spoiler, hidden", quote: "quote", codeBlock: "code block", listItem: "list item")),
            UnreadCounts(account: me, plaintext: DecryptedRelationPlaintext()), RoomListOrder(), SpaceGraph(),
        ]
        let feed = ChangeFeed()
        ScenarioAudit.register(store: fixture.store, sealing: fixture.keys, projections: projections)
        let writer = try FencedWriter(store: fixture.store, lease: lease, registry: try ProjectionRegistry(projections), sealing: fixture.keys, feed: feed)
        let readers = try ReaderPool(store: fixture.store, connections: ReaderCount(2), profile: .host, sealing: fixture.keys)
        let custody = ImmediateCustody()
        let sender = net.coordinator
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
        let sources = DecryptionSources(
            events: StoredEncryptedEvents(), membership: membership, relevance: relevance, backup: NoKeyBackup())
        return EngineOwner(
            fixture: fixture, writer: writer, readers: readers, feed: feed, kinds: kinds,
            crypto: CryptoIngest(device: own, creator: IntentCreator(kinds: kinds), sources: sources, consumers: [], keyBackup: .ignored, inlineBudget: inline),
            own: own, projections: projections, homeserverClock: ObservedHomeserverClock(continuous: net.clocks.continuous))
    }

    /// Writes the identity binding and Alice's Olm account the first time the store is owned.
    func prepareIdentity() async throws {
        let own = self.own
        let creator = IntentCreator(kinds: kinds)
        try await write { txn throws(StoreFailure) in
            guard try txn.query(BindingProbe.any, NoBindings()).isEmpty else {
                return
            }
            try txn.execute(TestBinding.insert, NoBindings(), effect: .bookkeeping)
            _ = try KeyMaintenance(creator: creator).createAccount(for: own, in: &txn)
        }
    }

    /// Records that this device has received since the epoch (`identity_binding.device_since`, which nothing in the
    /// engine tests' wiring writes), so every event of a test is newer than the device and an undecryptable one can
    /// be `keyNotYetReceived` (EI 1.20).
    func recordDeviceSinceEpoch() async throws {
        try await write { txn throws(StoreFailure) in
            try txn.execute(DeviceSince.epoch, NoBindings(), effect: .bookkeeping)
        }
    }

    /// The engine's parts over this owner, sending through `sender` (the coordinator unless given), its sends and byte
    /// counts external waits (`CoordinatorWait`), applying in units of `budget` and spilling a bootstrap chunk's body
    /// above `bootstrapSpill` (the production values unless a test lowers them to work with kilobytes of state).
    func parts(
        sender: (any RequestSender)? = nil, role: SyncRole = .app, observer: any SyncObserver = SilentSyncObserver(), ephemeral: EphemeralState = EphemeralState(),
        time: TimeSource? = nil, budget: SegmentBudget = .standard, bootstrapSpill: SpillThreshold = .standard
    ) -> SyncEngineParts {
        SyncEngineParts(
            store: fixture.store, writer: writer, readers: readers,
            sender: CoordinatorSends(base: ServerDateSender(base: sender ?? fixture.net.coordinator, clock: homeserverClock)),
            bytes: CoordinatorBytes(coordinator: fixture.net.coordinator), crypto: crypto,
            verification: VerificationService(
                device: own, creator: IntentCreator(kinds: kinds), clock: homeserverClock, room: UnavailableRoomTransport(),
                release: BlockedSendRelease(
                    context: EncryptionContext(device: own, facts: DataCoreRoomFacts(account: fixture.alice), policy: FixedSharingPolicy(.crossSignedOrIdentityless), homeserverClock: homeserverClock,
                        time: fixture.net.clocks.timeSource), kinds: kinds)),
            kinds: kinds, user: fixture.alice, role: role,
            time: time ?? fixture.net.clocks.timeSource, observer: observer, ephemeral: ephemeral, jitter: .none, budget: budget,
            bootstrapSpill: bootstrapSpill)
    }

    /// Runs one engine on a fresh stop until a snapshot satisfies `condition`, then returns the reason it stopped for.
    ///
    /// The engine stops itself at the first request it would send after the condition holds: its sender reads the
    /// store before each `/sync` (`StopOnceHeld`) and, once the condition holds, requests a terminating stop and sends
    /// nothing. So when this returns no request of the engine is on the wire, and no late long poll of it can reach the
    /// proxy after the test added a rule meant for the next engine; the wait for the state is the engine's own
    /// requests, never a timer or a deadline. An engine that stops before the condition holds fails the call.
    @discardableResult
    func syncOnce(
        observer: any SyncObserver = SilentSyncObserver(), time: TimeSource? = nil,
        until condition: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Bool
    ) async throws -> SyncStopReason {
        let stop = SyncStopSwitch()
        let gate = StopOnceHeld(base: fixture.net.coordinator, readers: readers, condition: condition, stop: stop)
        let reason = try await SyncEngine(parts: parts(sender: gate, observer: observer, time: time), stop: stop).run()
        guard gate.held else {
            throw HarnessFailure.malformed(what: "the store reaching the awaited state", reason: "the engine stopped first: \(reason)")
        }
        return reason
    }

    /// Runs an intent engine on the fixture's clocks until no live intent of `prefix` is left, or, given `done`, until the
    /// store shows the intents' work done while they may still wait for something else (a sent `e2ee.requestKey` then
    /// awaits the answer for two minutes). With `observation` `.windowOf(duration)`, the kind's intents first await the
    /// observation of their effect for `duration` before they send (an `e2ee.requestKey` gives the key 10 s to arrive
    /// by itself): the wait then lets every intent of the kind reach that wait, moves the clocks by `duration`, and
    /// waits for them to settle.
    ///
    /// The engine runs as tracked work of the clocks (`IntentEngine.runUntilQuiescent`), and each wait reads the store
    /// now and after each commit (`untilCommitted`): it ends when the last such intent moves on, and fails at once when
    /// the clocks' work goes idle (no request on the wire, nothing busy) while one is still there, since nothing can
    /// move it then without a new stimulus. Nothing is polled and no wall-clock deadline bounds it.
    func settleIntents(
        prefix: String, observation: ObservationWait = .none,
        done: (@Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Bool)? = nil
    ) async throws {
        let engine = IntentEngine(
            writer: writer, readers: readers, feed: feed, kinds: kinds, conditions: AlwaysOnline(), time: fixture.net.clocks.timeSource, jitter: .none)
        let pattern = prefix + "%"
        do {
            _ = try await engine.runUntilQuiescent()
            if case .windowOf(let window) = observation {
                _ = try await untilCommitted("every \(prefix) intent awaits its observation") { snapshot throws(StoreFailure) -> Bool? in
                    try snapshot.query(LiveIntentsOfKind.pending, pattern).isEmpty ? true : nil
                }
                await fixture.net.clocks.advance(by: window)
            }
            if let done {
                _ = try await untilCommitted("every \(prefix) intent did its work") { snapshot throws(StoreFailure) -> Bool? in
                    try done(snapshot) ? true : nil
                }
            } else {
                _ = try await untilCommitted("every \(prefix) intent settles") { snapshot throws(StoreFailure) -> Bool? in
                    try snapshot.query(LiveIntentsOfKind.live, pattern).isEmpty ? true : nil
                }
            }
        } catch {
            await engine.stop()
            throw error
        }
        await engine.stop()
    }

    /// Releases ownership (the writer closes and the lock goes).
    func release() async {
        await writer.release()
    }

    /// Runs `body` in one fenced write.
    @discardableResult
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        let now = fixture.net.clocks.timeSource.continuousNow
        return try await writer.write(.commandImport(.random()), context: CommitContext(attention: .none, now: now, receivedAt: now), body).value
    }

    /// Runs `body` on a reader snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }
}

/// The sender of `EngineOwner.syncOnce`: before each `/sync` it reads the store, and once `condition` holds it stops
/// the engine (a terminating stop) and fails the request as cancelled without sending it, so the engine returns at the
/// top of its loop with nothing on the wire. Other requests pass through.
final class StopOnceHeld: RequestSender {
    /// The sender that answers.
    private let base: any RequestSender
    /// The owner's readers.
    private let readers: ReaderPool
    /// The awaited state.
    private let condition: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Bool
    /// The engine's stop.
    private let stop: SyncStopSwitch
    /// Whether the condition held when the engine was stopped.
    private let reached = Mutex(false)

    /// A gate in front of `base` stopping `stop`'s engine once `condition` holds on a snapshot of `readers`.
    init(
        base: any RequestSender, readers: ReaderPool, condition: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Bool,
        stop: SyncStopSwitch
    ) {
        self.base = base
        self.readers = readers
        self.condition = condition
        self.stop = stop
    }

    /// Whether the engine was stopped because the condition held.
    var held: Bool {
        reached.withLock { $0 }
    }

    /// Stops the engine instead of sending a `/sync` once the condition holds; forwards everything else.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        if endpoint is Sync, await holds() {
            reached.withLock { $0 = true }
            stop.request(.terminating)
            throw .cancelled
        }
        return try await base.send(endpoint, scope: scope, options: options)
    }

    /// Forwards a read.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await base.read(endpoint, scope: scope, options: options)
    }

    /// Whether the condition holds now; a snapshot that cannot be read counts as not holding, and the engine's own
    /// reads then report the store's failure.
    private func holds() async -> Bool {
        do {
            return try await readers.read(condition).value
        } catch {
            return false
        }
    }
}

/// Whether the identity binding exists.
private enum BindingProbe: StoreQuery {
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

/// Whether the intents `EngineOwner.settleIntents` runs first await the observation of their effect for a window.
enum ObservationWait: Sendable {
    /// They send at once.
    case none
    /// They wait this long for their effect before they send.
    case windowOf(Duration)
}

/// The live intents whose kind matches a pattern.
enum LiveIntentsOfKind: StoreQuery {
    /// Pending or awaiting observation.
    case live
    /// Pending: the request is still to be sent.
    case pending

    /// The `LIKE` pattern.
    typealias Bindings = String
    /// The kind.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .live: "SELECT kind FROM intent WHERE kind LIKE ?1 AND state IN (1, 2)"
        case .pending: "SELECT kind FROM intent WHERE kind LIKE ?1 AND state = 1"
        }
    }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// Sets `identity_binding.device_since`.
private enum DeviceSince: StoreStatement {
    /// To the epoch.
    case epoch

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "UPDATE identity_binding SET device_since = 0 WHERE id = 1" }
    /// `account`.
    var module: SchemaModuleID { .account }
}
