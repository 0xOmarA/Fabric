import CryptoKit
import FabricAPI
import FabricCore
import FabricJSON
import FabricNotify
import FabricProtocol
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratch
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
    /// The registered intent kinds (the gap fill's, for `NotifyWorkJob`).
    let kinds: IntentKindRegistry
    /// Every registered projection.
    let projections: [any Projection]

    /// The policy the ledger was built with.
    let policy: CatchUpPolicy
    /// Whether the ledger's rings can be answered (a full account's unless a test says otherwise).
    let incomingCalls: any IncomingCallOffer
    /// Agent access's arrival journal the ledger writes (agent access 8.2): not recording unless a test passes one.
    let arrivals: ArrivalJournal

    /// A fresh store; `incomingCalls` answers whether a ring can be answered, the owner posts with `posting`, and the
    /// ledger writes `arrivals` (with its projection registered).
    static func make(
        policy: CatchUpPolicy = .standard, incomingCalls: any IncomingCallOffer = AnswerableCalls(), posting: PostingProfile = .standard,
        arrivals: ArrivalJournal = .notRecording()
    ) async throws -> LedgerFixture {
        let root = try TestScratch.newFolder(named: "ledger")
        let store = StoreLocation(root: FabricPaths(root: root), account: account)
        _ = try AccountStoreFile.create(store, modules: try modules(), creator: .app)
        return try await open(
            store, plaintext: ControlledPlaintext(), authenticity: ControlledAuthenticity(), homeserver: ControlledHomeserverClock(), policy: policy,
            incomingCalls: incomingCalls, posting: posting, arrivals: arrivals)
    }

    /// A fresh store under `root`, for a test that hands the store to a child process.
    static func create(at root: URL) async throws -> LedgerFixture {
        let store = StoreLocation(root: FabricPaths(root: root), account: account)
        _ = try AccountStoreFile.create(store, modules: try modules(), creator: .app)
        return try await adopt(root)
    }

    /// A new owner of the existing store under `root` with fresh memory: a child process taking over the store its
    /// parent created and released.
    static func adopt(_ root: URL) async throws -> LedgerFixture {
        try await open(
            StoreLocation(root: FabricPaths(root: root), account: account), plaintext: ControlledPlaintext(), authenticity: ControlledAuthenticity(),
            homeserver: ControlledHomeserverClock(), policy: .standard, incomingCalls: AnswerableCalls())
    }

    /// The same store owned again by a new owner (a new writer and ledger with fresh memory), after this one released
    /// it: a kill or a handover.
    func reopened() async throws -> LedgerFixture {
        await writer.release()
        return try await Self.open(
            store, plaintext: plaintext, authenticity: authenticity, homeserver: homeserver, policy: policy, incomingCalls: incomingCalls, arrivals: arrivals)
    }

    /// The account store's modules.
    static func modules() throws -> SchemaModuleSet {
        try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [VoIPModule.self, NotifyModule.self])
    }

    /// Acquires `store` and builds its writer, readers, projections and kinds.
    private static func open(
        _ store: StoreLocation, plaintext: ControlledPlaintext, authenticity: ControlledAuthenticity, homeserver: ControlledHomeserverClock,
        policy: CatchUpPolicy, incomingCalls: any IncomingCallOffer, posting: PostingProfile = .standard, arrivals: ArrivalJournal = .notRecording()
    ) async throws -> LedgerFixture {
        let modules = try modules()
        let keys = FixtureKeys()
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "spoiler, hidden", quote: "quote", codeBlock: "code block", listItem: "list item")
        let ledger = NotificationLedger(
            configuration: LedgerConfiguration(
                account: me, accountKey: account, plaintext: plaintext, authenticity: authenticity, homeserverClock: homeserver, vocabulary: words,
                policy: policy, incomingCalls: incomingCalls, posting: posting, arrivals: arrivals))
        let projections: [any Projection] = [
            RelationsIndex(ownUser: me, plaintext: plaintext), RoomSummary(ownUser: me, plaintext: plaintext, previewWords: words),
            UnreadCounts(account: me, plaintext: plaintext), CallStateProjection(ownUser: me, plaintext: plaintext), ledger,
            ArrivalProjection(journal: arrivals),
        ]
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: try ProjectionRegistry(projections), sealing: keys, feed: ChangeFeed())
        let readers = try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: keys)
        var kinds = IntentKindRegistry()
        let exchange = PageExchange(
            sender: RefusingSender(), account: account, writer: writer, settlement: FetchedEventSettlement(account: me, payloads: NoStoredPayloads()),
            anomalies: RoomAnomalies(kinds: kinds), time: .system)
        try kinds.register(NotificationGapFillKind(exchange: exchange, readers: readers, work: LedgerGapFillWorkSource(), throttle: GapFillThrottle()))
        return LedgerFixture(
            store: store, writer: writer, readers: readers, ledger: ledger, plaintext: plaintext, authenticity: authenticity, homeserver: homeserver, kinds: kinds,
            projections: projections, policy: policy, incomingCalls: incomingCalls, arrivals: arrivals)
    }

    /// Runs `body` in one fenced write with `origin`, the attention facts, and the receipt instant.
    @discardableResult
    func write<Value: Sendable>(
        _ origin: CommitOrigin, attention: AttentionFacts = .none, receivedAt: ContinuousClock.Instant? = nil, now: ContinuousClock.Instant? = nil,
        _ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value
    ) async throws -> Value {
        let current = now ?? ContinuousClock.now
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
