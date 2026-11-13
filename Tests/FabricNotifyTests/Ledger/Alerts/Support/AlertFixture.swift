import FabricCore
import FabricE2EE
import FabricJSON
import FabricNotify
import FabricProtocol
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import FabricVoIP
import FabricWork
import Foundation

/// An account store with DC's modules, EI's `e2ee`, ES's `voip` and PN's `notify`, its writer with DC's projections,
/// the call state and the notification ledger, optionally followed by the alert sources, and the intent engine with
/// `ReplyKind` registered.
///
/// The store is cloned from the process's template of these modules (`StoreTemplates`) by a `@concurrent` constructor,
/// and every transaction commits at an instant of `instants`, never read from the system clock; the intent engine runs
/// on a manual time source no test advances, since `ReplyKind`'s steps are all local and none waits.
///
/// The alert sources' inputs are written as their owners write them: replies are intents whose state the engine
/// records (with FabricWork's `outgoing` mark), verification flows go through EI's `VerificationFlowStore.save`
/// (with its `trust` mark at the own user).
struct AlertFixture: Sendable {
    /// The account's user.
    static let me = try! UserId("@me:example.org")
    /// The account's key.
    static let account = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// This device.
    static let device = OwnDevice(user: me, device: try! DeviceId("MEDEV"), account: account)

    /// The writer.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// The change feed.
    let feed: ChangeFeed
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// The registered projections.
    let registry: ProjectionRegistry
    /// The ledger as registered.
    let ledger: NotificationLedger
    /// The alert sources over this store's ledger, whether or not they are registered.
    let alerts: NotificationAlertSources
    /// The homeserver clock the test sets.
    let homeserver: ControlledHomeserverClock
    /// The instants transactions commit at.
    let instants: CommitInstants
    /// The time the intent engine runs on.
    let time: ManualTimeSource

    /// A fresh store whose writer runs the alert sources when `sources` registers them.
    @concurrent static func make(_ sources: AlertRegistration = .registered) async throws -> AlertFixture {
        let root = try TestScratch.newFolder(named: "alerts")
        let store = StoreLocation(root: FabricPaths(root: root), account: account)
        let modules = try SchemaModuleSet.accountStore(
            AccountSchema.dataCoreModules + [BindingStandInModule.self, E2EEModule.self, VoIPModule.self, NotifyModule.self])
        _ = try await StoreTemplates.createAccountStore(store, modules: modules, creator: .app)
        let time = ManualTimeSource()
        let plaintext = ControlledPlaintext()
        let homeserver = ControlledHomeserverClock()
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "spoiler, hidden", quote: "quote", codeBlock: "code block", listItem: "list item")
        let ledger = NotificationLedger(
            configuration: LedgerConfiguration(
                account: me, accountKey: account, plaintext: plaintext, authenticity: StoredMessageAuthenticity(device: device), homeserverClock: homeserver,
                vocabulary: words))
        let alerts = NotificationAlertSources(ledger: ledger, device: device)
        let base: [any Projection] = [
            RelationsIndex(ownUser: me, plaintext: plaintext), RoomSummary(ownUser: me, plaintext: plaintext, previewWords: words),
            UnreadCounts(account: me, plaintext: plaintext), CallStateProjection(ownUser: me, plaintext: plaintext), ledger,
        ]
        let projections: [any Projection] =
            switch sources {
            case .registered: base + [alerts]
            case .notRegistered: base
            }
        let registry = try ProjectionRegistry(projections)
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let feed = ChangeFeed()
        let writer = try FencedWriter(store: store, lease: lease, registry: registry, sealing: FixtureKeys(), feed: feed)
        let readers = try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: FixtureKeys())
        var kinds = IntentKindRegistry()
        try kinds.register(ReplyKind())
        return AlertFixture(
            writer: writer, readers: readers, feed: feed, kinds: kinds, registry: registry, ledger: ledger, alerts: alerts, homeserver: homeserver,
            instants: CommitInstants(of: time.continuous), time: time)
    }

    /// Runs `body` in one fenced write committing and received at `now` (`instants.now` when not named).
    @discardableResult
    func write<Value: Sendable>(
        _ origin: CommitOrigin = .commandImport(.random()), now: ContinuousClock.Instant? = nil,
        _ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value
    ) async throws -> Value {
        let current = now ?? instants.now
        return try await writer.write(origin, context: CommitContext(attention: .none, now: current, receivedAt: current), body).value
    }

    /// Runs `body` on a reader snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }

    /// Interns `rooms`, as the room's first sync does.
    func intern(_ rooms: [RoomId]) async throws {
        try await write { txn throws(StoreFailure) in
            for room in rooms {
                _ = try txn.intern(room)
            }
        }
    }

    /// Imports a reply into `room` from `origin` and runs it once with `outcome`; returns its intent.
    @discardableResult
    func reply(in room: RoomId, from origin: CommandOrigin, _ outcome: ReplyOutcome) async throws -> IntentID {
        let id = IntentID.random()
        let creator = IntentCreator(kinds: kinds)
        let new = NewIntent<ReplyKind>(
            id: id, payload: ReplyPayload(room: room, outcome: outcome), key: IdempotencyKey(kind: ReplyKind.id, naturalText: id.description),
            source: .command(origin), dependencies: [], trace: .random())
        try await write { txn throws(StoreFailure) in _ = try creator.insert(new, in: &txn) }
        try await settle(id)
        return id
    }

    /// The user's retry of a parked or failed reply: its next run does `outcome`.
    func retry(_ id: IntentID, _ outcome: ReplyOutcome) async throws {
        let control = IntentControl(kinds: kinds)
        try await write { txn throws(StoreFailure) in
            _ = try control.amend(id, as: ReplyKind.self, in: &txn) { payload in ReplyPayload(room: payload.room, outcome: outcome) }
            _ = try control.reopen(id, in: &txn)
        }
        try await settle(id)
    }

    /// The user's cancel of a reply.
    func cancel(_ id: IntentID) async throws {
        let control = IntentControl(kinds: kinds)
        try await write { txn throws(StoreFailure) in _ = try control.cancel(id, in: &txn) }
    }

    /// Runs the intent engine until `id` settles, then stops it.
    func settle(_ id: IntentID) async throws {
        let engine = IntentEngine(writer: writer, readers: readers, feed: feed, kinds: kinds, conditions: AlwaysOnline(), time: time.timeSource, jitter: .none)
        let task = Task { try await engine.run() }
        _ = await engine.handle(for: id).outcome()
        task.cancel()
        _ = await task.result
    }

    /// Writes a verification flow as EI does (marking `trust` at the own user).
    func flow(_ flow: TestFlow) async throws {
        let stored = try flow.stored()
        try await write { txn throws(StoreFailure) in try VerificationFlowStore.save(stored, own: Self.me, in: &txn) }
    }

    /// What the store shows for the alert of `key`: its row's state and the texts of its live presented rows.
    func view(_ key: AlertKey) async throws -> AlertView {
        try await read { snapshot throws(StoreFailure) in
            let digest = AlertKeyDigest(of: key)
            var texts: [NotificationText] = []
            for row in try LedgerInspection.presented(in: snapshot) where row.state == .pending || row.state == .delivered {
                guard case .alert(_, let found, _)? = try? row.identifier.parts.subject, found == digest,
                    let request = try LedgerInspection.request(of: row, in: snapshot)
                else {
                    continue
                }
                texts.append(request.text)
            }
            return AlertView(state: try LedgerInspection.alert(key, in: snapshot)?.state, live: texts)
        }
    }

    /// Every presented row of any generation of the alert of `key`, by decision.
    func presented(_ key: AlertKey) async throws -> [PresentedRow] {
        try await read { snapshot throws(StoreFailure) in
            let digest = AlertKeyDigest(of: key)
            return try LedgerInspection.presented(in: snapshot).filter { row in
                guard case .alert(_, let found, _)? = try? row.identifier.parts.subject else {
                    return false
                }
                return found == digest
            }
        }
    }

    /// The reconciler's record that the user removed the delivered notification of `row`: the add first, then the
    /// dismissal (PN 1.8.3).
    func dismiss(_ row: PresentedRow) async throws {
        let ledger = self.ledger
        try await write { txn throws(StoreFailure) in
            _ = try ledger.recordAdded(row.identifier, revision: row.revision, build: [1], in: &txn)
            try ledger.recordDismissals([row.identifier], in: &txn)
        }
    }

    /// The projections whose stored account-scope digest differs from their rebuild's.
    func auditMismatches() async throws -> [ProjectionName] {
        try await ProjectionAudit(registry: registry, readers: readers).audit([.account]).mismatches.map(\.projection)
    }

    /// Rebuilds the account's alerts from the committed rows, as the audit's repair does.
    func rebuildAlerts() async throws {
        let alerts = self.alerts
        try await write(.job(.projectionAudit, .random())) { txn throws(StoreFailure) in try alerts.rebuild(.account, in: &txn) }
    }

    /// Releases ownership.
    func release() async {
        await writer.release()
    }
}

/// Whether a fixture's writer runs the alert sources.
enum AlertRegistration: Sendable {
    /// After the ledger.
    case registered
    /// Not at all (a store whose alerts only a rebuild derives).
    case notRegistered
}

/// What the store shows for one alert key.
struct AlertView: Sendable, Equatable {
    /// The alert row's state, absent without a row.
    let state: AlertState?
    /// The texts of its pending or delivered presented rows.
    let live: [NotificationText]
}

/// A verification flow a test writes.
struct TestFlow: Sendable {
    /// The flow ID.
    let id: String
    /// Who the peer is.
    let peer: UserId
    /// The peer's device.
    let device: DeviceId?
    /// How it travels.
    let transport: FlowTransport
    /// Whether this device started it.
    let role: FlowRole
    /// Its phase.
    let phase: VerificationPhase
    /// Its deadline.
    let expiresAt: ServerInstant

    /// A request `peer` sent this device, waiting for the user.
    static func request(_ id: String, from peer: UserId, device: DeviceId?, transport: FlowTransport = .toDevice, expiresAt: ServerInstant) -> TestFlow {
        TestFlow(id: id, peer: peer, device: device, transport: transport, role: .responder, phase: requested, expiresAt: expiresAt)
    }

    /// The same flow in `phase`.
    func with(_ phase: VerificationPhase) -> TestFlow {
        TestFlow(id: id, peer: peer, device: device, transport: transport, role: role, phase: phase, expiresAt: expiresAt)
    }

    /// The same flow with this device as the initiator.
    func initiatedHere() -> TestFlow {
        TestFlow(id: id, peer: peer, device: device, transport: transport, role: .initiator, phase: phase, expiresAt: expiresAt)
    }

    /// A received request phase.
    static let requested = VerificationPhase.requested(
        RequestInfo(ourMethods: VerificationMachine.supportedMethods, theirMethods: [.sasV1], targets: [], origin: .received(requestedAt: 0), buffered: []))
}

/// The network is always up and credentials never change.
struct AlwaysOnline: WorkConditions {
    /// A satisfied path.
    func current() -> WorkConditionSnapshot {
        WorkConditionSnapshot(path: .satisfied, credentials: CredentialEpoch(1))
    }

    /// No changes.
    func events() -> TrackedStream<WorkConditionEvent> {
        .ended()
    }
}
