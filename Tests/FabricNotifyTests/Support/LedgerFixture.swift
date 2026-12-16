import CryptoKit
import FabricAPI
import FabricCore
import FabricJSON
import FabricNotify
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import FabricVoIP
import FabricWork
import Foundation
import Synchronization

/// An account store with DC's modules, ES's `voip` module and PN's `notify` module, its writer with DC's
/// projections, ES's call state and the notification ledger, and the readers around it.
///
/// Events are placed through DC's own `TimelineMerge` in transactions whose `CommitOrigin` the test chooses, so
/// the ledger sees the evidence of a sync segment (window, segment, position), a gap-fill page, a visible-gap
/// page or a job exactly as DC's writers would give it. Room facts DC's ingest would write (own membership and
/// its epochs, members, receipts, redactions, decryptions) are written directly with the marks DC makes.
///
/// The store is cloned from the process's template of these modules (`StoreTemplates`, docs/TESTING.md 2, Stores),
/// so a test pays neither the schema nor a creation commit, and the fixture's constructors are `@concurrent`, off
/// the main actor. Every transaction commits at an instant of `instants`, which only the test moves: no instant is
/// read from the system clock, so the ledger's comparisons of instants (late sound, ring lifetimes) are exact.
struct LedgerFixture: Sendable {
    /// The account's user.
    static let me = try! UserId("@me:example.org")
    /// The account's key.
    static let account = try! AccountKey("0123456789abcdef0123456789abcdef")

    /// The store.
    let store: StoreLocation
    /// The writer.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// The ledger as registered.
    let ledger: NotificationLedger
    /// Decrypted payloads the test controls.
    let plaintext: ControlledPlaintext
    /// The authenticity of decrypted events, which the test controls.
    let authenticity: ControlledAuthenticity
    /// The homeserver clock the test controls.
    let homeserver: ControlledHomeserverClock
    /// The instants transactions commit at, which the test controls.
    let instants: CommitInstants
    /// The time the gap-fill kind's page exchange runs on: manual, never advanced, since its sender refuses at once.
    let time: ManualTimeSource
    /// The registered intent kinds: the gap fill's, for `NotifyWorkJob`, and the room repair's, which a quarantine
    /// queues (neither ever runs: their sender refuses every request).
    let kinds: IntentKindRegistry
    /// The anomaly recorder over `kinds`, through which DC's quarantine write queues the room's repair.
    let anomalies: RoomAnomalies
    /// Every registered projection.
    let projections: [any Projection]

    /// The policy the ledger was built with.
    let policy: CatchUpPolicy
    /// Whether the ledger's rings can be answered (a full account's unless a test says otherwise).
    let incomingCalls: any IncomingCallOffer
    /// Agent access's arrival journal the ledger writes (agent access 8.2): not recording unless a test passes one.
    let arrivals: ArrivalJournal
    let projectsActivity: Bool

    /// A fresh store; `incomingCalls` answers whether a ring can be answered, the owner posts with `posting`, and the
    /// ledger writes `arrivals` (with its projection registered).
    @concurrent static func make(
        policy: CatchUpPolicy = .standard, incomingCalls: any IncomingCallOffer = AnswerableCalls(), posting: PostingProfile = .standard,
        arrivals: ArrivalJournal = .notRecording(), projectsActivity: Bool = false, initialSchema: SchemaModuleSet? = nil
    ) async throws -> LedgerFixture {
        let root = try TestScratch.newFolder(named: "ledger")
        let store = StoreLocation(root: FabricPaths(root: root), account: account)
        _ = try await StoreTemplates.createAccountStore(store, modules: try initialSchema ?? modules(), creator: .app)
        let time = ManualTimeSource()
        return try await open(
            store,
            parts: OwnerParts(
                plaintext: ControlledPlaintext(), authenticity: ControlledAuthenticity(), homeserver: ControlledHomeserverClock(),
                instants: CommitInstants(of: time.continuous), time: time),
            policy: policy, incomingCalls: incomingCalls, posting: posting, arrivals: arrivals, projectsActivity: projectsActivity)
    }

    /// A fresh store under `root`, for a test that runs owners of the store in crash-world incarnations of `root`.
    @concurrent static func create(at root: URL) async throws -> LedgerFixture {
        let store = StoreLocation(root: FabricPaths(root: root), account: account)
        _ = try await StoreTemplates.createAccountStore(store, modules: try modules(), creator: .app)
        return try await adopt(root)
    }

    /// A new owner of the existing store under `root` with fresh memory: a process taking over the store its
    /// predecessor created and released, or left behind when it was killed.
    @concurrent static func adopt(_ root: URL) async throws -> LedgerFixture {
        let time = ManualTimeSource()
        return try await open(
            StoreLocation(root: FabricPaths(root: root), account: account),
            parts: OwnerParts(
                plaintext: ControlledPlaintext(), authenticity: ControlledAuthenticity(), homeserver: ControlledHomeserverClock(),
                instants: CommitInstants(of: time.continuous), time: time),
            policy: .standard, incomingCalls: AnswerableCalls())
    }

    /// The same store owned again by a new owner (a new writer and ledger with fresh memory), after this one released
    /// it: a kill or a handover. The test's controls (plaintext, authenticity, homeserver clock, commit instants) and
    /// the arrival journal carry over, as they stand for the world outside the owner; the new owner posts with the
    /// standard profile, as one taking a silent owner's store over does (agent access 2.4).
    @concurrent func reopened(projectsActivity: Bool? = nil) async throws -> LedgerFixture {
        await writer.release()
        return try await Self.open(
            store,
            parts: OwnerParts(plaintext: plaintext, authenticity: authenticity, homeserver: homeserver, instants: instants, time: time),
            policy: policy, incomingCalls: incomingCalls, arrivals: arrivals, projectsActivity: projectsActivity ?? self.projectsActivity)
    }

    /// The account store's modules.
    static func modules() throws -> SchemaModuleSet {
        try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [VoIPModule.self, NotifyModule.self])
    }

    /// Acquires `store` and builds its writer, readers, projections and kinds over the test's controls `parts`, the
    /// owner posting with `posting` and the ledger writing `arrivals`.
    private static func open(
        _ store: StoreLocation, parts: OwnerParts, policy: CatchUpPolicy, incomingCalls: any IncomingCallOffer, posting: PostingProfile = .standard,
        arrivals: ArrivalJournal = .notRecording(), projectsActivity: Bool = false
    ) async throws -> LedgerFixture {
        let modules = try modules()
        let keys = FixtureKeys()
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "spoiler, hidden", quote: "quote", codeBlock: "code block", listItem: "list item")
        let ledger = NotificationLedger(
            configuration: LedgerConfiguration(
                account: me, accountKey: account, plaintext: parts.plaintext, authenticity: parts.authenticity, homeserverClock: parts.homeserver,
                vocabulary: words, policy: policy, incomingCalls: incomingCalls, posting: posting, arrivals: arrivals), projectsActivity: projectsActivity)
        let projections: [any Projection] = [
            RelationsIndex(ownUser: me, plaintext: parts.plaintext), RoomSummary(ownUser: me, plaintext: parts.plaintext, previewWords: words),
            UnreadCounts(account: me, plaintext: parts.plaintext), CallStateProjection(ownUser: me, plaintext: parts.plaintext), ledger,
            ArrivalProjection(journal: arrivals),
        ]
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: try ProjectionRegistry(projections), sealing: keys, feed: ChangeFeed())
        let readers = try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: keys)
        var kinds = IntentKindRegistry()
        let steps = StateSnapshotSteps(sender: RefusingSender(), account: account, readers: readers, paths: store.paths, ingest: RoomStateIngest(account: me))
        try kinds.register(RepairRoomKind(steps: steps, account: me, projections: projections))
        let anomalies = RoomAnomalies(kinds: kinds)
        let exchange = PageExchange(
            sender: RefusingSender(), account: account, writer: writer, settlement: FetchedEventSettlement(account: me, payloads: NoStoredPayloads()),
            anomalies: anomalies, time: parts.time.timeSource)
        try kinds.register(NotificationGapFillKind(exchange: exchange, readers: readers, work: LedgerGapFillWorkSource(), throttle: GapFillThrottle()))
        return LedgerFixture(
            store: store, writer: writer, readers: readers, ledger: ledger, plaintext: parts.plaintext, authenticity: parts.authenticity,
            homeserver: parts.homeserver, instants: parts.instants, time: parts.time, kinds: kinds, anomalies: anomalies, projections: projections,
            policy: policy, incomingCalls: incomingCalls, arrivals: arrivals, projectsActivity: projectsActivity)
    }

    /// Runs `body` in one fenced write with `origin` and the attention facts, committing at `now` and received at
    /// `receivedAt` (each `instants.now` when not named; a received instant defaults to the commit instant).
    @discardableResult
    func write<Value: Sendable>(
        _ origin: CommitOrigin, attention: AttentionFacts = .none, receivedAt: ContinuousClock.Instant? = nil, now: ContinuousClock.Instant? = nil,
        _ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value
    ) async throws -> Value {
        let current = now ?? instants.now
        return try await writer.write(origin, context: CommitContext(attention: attention, now: current, receivedAt: receivedAt ?? current), body).value
    }

    /// Runs `body` on a reader snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }

    /// Releases ownership.
    func release() async {
        await writer.release()
    }
}

/// What a fixture's owner is built over besides the store: the test's controls of the world outside the owner, which
/// a new owner of the same store keeps.
struct OwnerParts: Sendable {
    /// Decrypted payloads.
    let plaintext: ControlledPlaintext
    /// Authenticity of decrypted events.
    let authenticity: ControlledAuthenticity
    /// The homeserver clock.
    let homeserver: ControlledHomeserverClock
    /// The commit instants.
    let instants: CommitInstants
    /// The manual time.
    let time: ManualTimeSource
}

/// Decrypted payloads a test sets per event, read identically by the ledger, the counts and the call state.
final class ControlledPlaintext: RelationPlaintextSource, CallPlaintextSource {
    /// The payloads by event integer.
    private let payloads = Mutex<[Int64: DecryptedPayload]>([:])

    /// No payloads.
    init() {}

    /// Makes `event` decrypt to `type` and `content`.
    func decrypt(_ event: EventNid, type: String, content: JSONValue) {
        payloads.withLock { $0[event.value] = DecryptedPayload(type: type, content: RawJSON(bytes: content.encoded())) }
    }

    /// The relations view in a transaction.
    func plaintext(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RelationPlaintext {
        relation(event)
    }

    /// The relations view in a snapshot.
    func plaintext(of event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RelationPlaintext {
        relation(event)
    }

    /// The call view in a transaction.
    func plaintext(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> CallPlaintext {
        call(event)
    }

    /// The call view in a snapshot.
    func plaintext(of event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> CallPlaintext {
        call(event)
    }

    /// The relations view of a payload.
    private func relation(_ event: EventNid) -> RelationPlaintext {
        guard let payload = payloads.withLock({ $0[event.value] }) else {
            return .notDecrypted
        }
        return .decrypted(DecryptedRelationContent(type: payload.type, content: payload.content, version: [1]))
    }

    /// The call view of a payload.
    private func call(_ event: EventNid) -> CallPlaintext {
        guard let payload = payloads.withLock({ $0[event.value] }) else {
            return .notDecrypted
        }
        return .decrypted(DecryptedCallContent(type: payload.type, content: payload.content))
    }
}

/// One decrypted payload.
private struct DecryptedPayload: Sendable {
    /// Its type.
    let type: String
    /// Its content bytes.
    let content: RawJSON
}

/// A homeserver clock the test sets.
final class ControlledHomeserverClock: HomeserverClock {
    /// The current time, unknown until set.
    private let current = Mutex<Knowledge<ServerInstant>>(.unknown(.notYetLoaded))

    /// An unknown clock.
    init() {}

    /// The time now.
    var now: Knowledge<ServerInstant> {
        current.withLock { $0 }
    }

    /// Sets the time.
    func set(_ instant: ServerInstant) {
        current.withLock { $0 = .known(instant) }
    }
}

/// A request sender that refuses every request (the gap-fill kind is registered only so intents can be created).
struct RefusingSender: RequestSender {
    /// Refuses.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        throw .localFault(.unclassifiedTransportOutcome)
    }

    /// Refuses.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        throw .localFault(.unclassifiedTransportOutcome)
    }
}

/// A sealing key source holding one fixed key.
final class FixtureKeys: SealingKeyProvider {
    /// The key.
    private let key: SealingKey?

    /// SHA-256 of a constant.
    init() {
        key = try? SealingKey(SecretBytes(Array(SHA256.hash(data: Data("fabric notify ledger tests".utf8)))))
    }

    /// The key.
    func currentSealingKey() -> SealingKeyRead {
        guard let key else {
            return .unavailable(.locked)
        }
        return .available(key)
    }
}
