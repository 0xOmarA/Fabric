import CryptoKit
import FabricCore
import FabricJSON
import FabricNotify
import FabricRichText
import FabricSQLite
import FabricStore
import FabricStrings
import FabricSync
import FabricTestDoubles
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import FabricVoIP
import Foundation
import Synchronization

/// One owner of an account store with DC's projections, ES's call state and PN's ledger, and its poster: a
/// `PresentationReconciler` over a `RecordingPresenter` of a shared notification center, on a test clock.
///
/// The store is cloned from the process's template of the module set (`StoreTemplates`) under the test VFS, which
/// records each sync instead of flushing it, so a fixture costs a clone and one adoption transaction instead of a
/// store creation and its full syncs (docs/TESTING.md 2 "Stores"). Every commit the fixture writes begins at the
/// owner's continuous clock (`write`), so a test reads the instants of its commits off the clock it moves.
///
/// Decisions come from the real ledger: events are placed through DC's `TimelineMerge` in live sync segments, so
/// presents, updates, withdrawals, rings and re-alerts are what the ledger decides. `reopened` releases the writer
/// and builds a new owner (fresh ledger memory, fresh reconciler) over the same store and center: a kill, a
/// restart or a handover to the other role.
struct PosterFixture: Sendable {
    /// The account's user.
    static let me = try! UserId("@me:example.org")
    /// The account's key.
    static let account = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// Another account's key.
    static let otherAccount = try! AccountKey("fedcba9876543210fedcba9876543210")

    /// The store.
    let store: StoreLocation
    /// The writer.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// The readers' sealing keys, which count every payload a reader opens.
    let readerKeys: PosterKeys
    /// The writer's change feed.
    let feed: ChangeFeed
    /// The ledger as registered.
    let ledger: NotificationLedger
    /// Decrypted payloads (none: every event here is clear).
    let plaintext: PosterPlaintext
    /// The homeserver clock.
    let homeserver: PosterHomeserverClock
    /// The shared notification center.
    let center: SharedNotificationCenter
    /// This owner's presenter.
    let presenter: RecordingPresenter
    /// The clocks.
    let time: TestTimeSource
    /// System-wide input idle time.
    let idle: PosterIdle
    /// The permission monitor.
    let authorization: AuthorizationMonitor
    /// The reconciler.
    let reconciler: PresentationReconciler
    /// The `now` of every job transaction that changed ledger rows.
    let jobs: JobCommitProbe
    /// The census the reconciler meters its scans in (`notify.liveScanRows`, backbone 6.4), shared with the owners
    /// `reopened` builds, as one process's census is.
    let census: ResourceCensus
    /// The test VFS world of the store's files when the fixture was made `observed`: its sync ledger shows what each
    /// commit synced.
    let world: SQLiteTestWorld?

    /// A fresh store and center; the reconciler meters its scans in `census`, each pass waits in its record at
    /// `recordGate` when one is given, before the record reaches the writer, and the store's files join a test VFS world
    /// whose sync ledger the test reads when `observed`.
    static func make(
        build: BuildStamp = BuildStamp(bytes: [1]), list: DeliveredListMode = .shared, center: SharedNotificationCenter = SharedNotificationCenter(),
        role: AuthorizationRole = .headless, health: (any PosterHealthSink)? = nil, activity: any ActivityAssertions = NoActivityAssertions(),
        census: ResourceCensus = .standalone(), recordGate: ClockFreeLatch? = nil, observed: Bool = false
    ) async throws -> PosterFixture {
        let root = try TestScratch.newFolder(named: "poster")
        let world = observed ? try TestStorage.world(at: root) : nil
        let store = StoreLocation(root: FabricPaths(root: root), account: account)
        _ = try await StoreTemplates.createAccountStore(store, modules: try modules(), creator: .app)
        return try await open(
            store, center: center, build: build, list: list, role: role, health: health, plaintext: PosterPlaintext(), homeserver: PosterHomeserverClock(),
            time: TestTimeSource(), activity: activity, census: census, recordGate: recordGate, world: world)
    }

    /// A fresh store under `root`, for a test that hands the store to a successor owner (a crash world's clone).
    static func create(at root: URL, center: SharedNotificationCenter) async throws -> PosterFixture {
        let store = StoreLocation(root: FabricPaths(root: root), account: account)
        _ = try await StoreTemplates.createAccountStore(store, modules: try modules(), creator: .app)
        return try await adopt(root, center: center)
    }

    /// A new owner of the existing store under `root` with fresh memory: a child process taking over the store its
    /// parent created and released.
    static func adopt(_ root: URL, center: SharedNotificationCenter) async throws -> PosterFixture {
        try await open(
            StoreLocation(root: FabricPaths(root: root), account: account), center: center, build: BuildStamp(bytes: [1]), list: .shared, role: .headless,
            health: nil, plaintext: PosterPlaintext(), homeserver: PosterHomeserverClock(), time: TestTimeSource(), census: .standalone())
    }

    /// A new owner of the same store and center after this one released it, metering in the same census.
    func reopened(build: BuildStamp? = nil, list: DeliveredListMode = .shared, role: AuthorizationRole = .headless) async throws -> PosterFixture {
        await writer.release()
        return try await Self.open(
            store, center: center, build: build ?? presenter.build, list: list, role: role, health: nil, plaintext: plaintext, homeserver: homeserver,
            time: TestTimeSource(), census: census)
    }

    /// The account store's modules.
    static func modules() throws -> SchemaModuleSet {
        try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [VoIPModule.self, NotifyModule.self])
    }

    /// Acquires `store` and builds the owner and its poster, whose reconciler meters its scans in `census`.
    private static func open(
        _ store: StoreLocation, center: SharedNotificationCenter, build: BuildStamp, list: DeliveredListMode, role: AuthorizationRole,
        health: (any PosterHealthSink)?, plaintext: PosterPlaintext, homeserver: PosterHomeserverClock, time: TestTimeSource,
        activity: any ActivityAssertions = NoActivityAssertions(), census: ResourceCensus, recordGate: ClockFreeLatch? = nil,
        world: SQLiteTestWorld? = nil
    ) async throws -> PosterFixture {
        let modules = try modules()
        let keys = PosterKeys()
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "spoiler, hidden", quote: "quote", codeBlock: "code block", listItem: "list item")
        let ledger = NotificationLedger(
            configuration: LedgerConfiguration(
                account: me, accountKey: account, plaintext: plaintext, authenticity: NoMessageAuthenticity(), homeserverClock: homeserver, vocabulary: words))
        let jobs = JobCommitProbe()
        let projections: [any Projection] = [
            RelationsIndex(ownUser: me, plaintext: plaintext), RoomSummary(ownUser: me, plaintext: plaintext, previewWords: words),
            UnreadCounts(account: me, plaintext: plaintext), CallStateProjection(ownUser: me, plaintext: plaintext), ledger, jobs,
        ]
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let feed = ChangeFeed()
        ScenarioAudit.register(store: store, sealing: keys, projections: projections)
        let writer = try FencedWriter(store: store, lease: lease, registry: try ProjectionRegistry(projections), sealing: keys, feed: feed)
        let readerKeys = PosterKeys()
        let readers = try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: readerKeys)
        let presenter = RecordingPresenter(center: center, build: build, label: "owner", listing: list)
        let idle = PosterIdle()
        let authorization = AuthorizationMonitor(presenter: presenter, role: role, presence: idle, time: time.timeSource, sink: nil)
        let parts = ReconcilerParts(
            account: account, presenter: presenter, authorization: authorization, ledger: ledger, writer: writer, readers: readers, feed: feed,
            renderer: NotificationTextRenderer(resolver: L10nResolver(translations: [:])), build: build, list: list, poster: .app, health: health, activity: activity,
            records: recordGate.map { HeldRecordCommits(writer: writer, gate: $0) })
        return PosterFixture(
            store: store, writer: writer, readers: readers, readerKeys: readerKeys, feed: feed, ledger: ledger, plaintext: plaintext, homeserver: homeserver, center: center,
            presenter: presenter, time: time, idle: idle, authorization: authorization,
            reconciler: PresentationReconciler(parts: parts, time: time.timeSource, census: census), jobs: jobs, census: census, world: world)
    }

    /// Runs `body` in one fenced write with `origin`, begun and received at the owner's continuous clock's reading, as
    /// the owner's sync and jobs stamp their commits (backbone 3.7, CR-W6-4).
    @discardableResult
    func write<Value: Sendable>(_ origin: CommitOrigin, _ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        let now = time.timeSource.continuousNow
        return try await writer.write(origin, context: CommitContext(attention: .none, now: now, receivedAt: now), body).value
    }

    /// Runs `body` on a reader snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }

    /// How many of the commits `subscription` delivered so far are transactions of `job`; drains them.
    static func commits(of job: JobName, drainedFrom subscription: ChangeSubscription) -> Int {
        subscription.drain().filter { record in
            guard case .job(let committed, _) = record.origin else {
                return false
            }
            return committed == job
        }.count
    }

    /// Releases ownership.
    func release() async {
        await writer.release()
    }
}

/// Decrypted payloads: none, every event of these tests is clear.
final class PosterPlaintext: RelationPlaintextSource, CallPlaintextSource {
    /// No payloads.
    init() {}

    /// Not decrypted.
    func plaintext(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RelationPlaintext {
        .notDecrypted
    }

    /// Not decrypted.
    func plaintext(of event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RelationPlaintext {
        .notDecrypted
    }

    /// Not decrypted.
    func plaintext(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> CallPlaintext {
        .notDecrypted
    }

    /// Not decrypted.
    func plaintext(of event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> CallPlaintext {
        .notDecrypted
    }
}

/// A homeserver clock the test sets.
final class PosterHomeserverClock: HomeserverClock {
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

/// System-wide input idle time the test sets (the user is present by default).
final class PosterIdle: InputIdleSource {
    /// The idle time.
    private let idle = Mutex<Duration>(.seconds(1))

    /// A present user.
    init() {}

    /// The idle time now.
    func idleNow() -> Duration {
        idle.withLock { $0 }
    }

    /// Sets the idle time.
    func set(_ duration: Duration) {
        idle.withLock { $0 = duration }
    }
}

/// A sealing key source holding one fixed key, counting how often it is asked for it (once per seal or unseal).
final class PosterKeys: SealingKeyProvider {
    /// The key.
    private let key: SealingKey?
    /// The reads so far.
    private let reads = Mutex(0)

    /// SHA-256 of a constant.
    init() {
        key = try? SealingKey(SecretBytes(Array(SHA256.hash(data: Data("fabric poster tests".utf8)))))
    }

    /// How often the key was read.
    var readCount: Int {
        reads.withLock { $0 }
    }

    /// The key.
    func currentSealingKey() -> SealingKeyRead {
        reads.withLock { $0 += 1 }
        guard let key else {
            return .unavailable(.locked)
        }
        return .available(key)
    }
}

/// The reconciler's record commits held at a gate no clock opens before they reach the owner's writer: a pass held in
/// its record, its adds made and not yet recorded, for as long as the test wants. The writer stays free meanwhile, so
/// the test can commit what the user or the sync does while the pass is held.
struct HeldRecordCommits: PassRecordCommitting {
    /// The owner's writer.
    let writer: FencedWriter
    /// Where each record commit waits.
    let gate: ClockFreeLatch

    /// Waits at the gate, then commits through the writer as production does (`FencedWriter.commitRecord`).
    func commitRecord(
        _ origin: CommitOrigin, context: CommitContext, _ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Int
    ) async throws(StoreFailure) -> Int {
        await gate.pass()
        return try await writer.commitRecord(origin, context: context, body)
    }
}
