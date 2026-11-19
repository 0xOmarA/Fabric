import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricSQLite
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation
import Synchronization

/// The send pipeline over a fresh store and a scripted homeserver (DC 12): DC's modules and EI's `e2ee` module (a sent
/// in-room verification request becomes a flow) with the relations index, EI's history share (an invite to an encrypted
/// room creates one, EI 1.30), the send kinds and their handlers, `sync.fillHistory` over a pagination controller of the
/// scripted server (the agent-access status tests read it), the inbox with its submitter and importer, and an intent engine run on demand.
/// The room `room` is joined from a complete snapshot, so its encryption is confirmed unencrypted.
///
/// The store is cloned from the process's template (`StoreTemplates`), and the pipeline, the importer and every engine
/// `settle(_:)` and `launch(watching:)` start run on the one manual time source `time`, which only the test moves: a
/// retry's backoff or an observation deadline passes when the test advances it by exactly that much, and
/// `settle(_:)` returns when the engine has nothing left to do (`IntentEngine.runUntilQuiescent()`), so what a test
/// reads afterwards is the engine's final word until its next stimulus, with no polling and no wall-clock deadline.
///
/// ```swift
/// let harness = try await SendHarness.make()
/// let send = try await harness.submit(try SendHarness.text("hello"))
/// #expect(try await harness.settle(send) == .succeeded)
/// ```
struct SendHarness {
    /// The account.
    static let me = UnreadFixture.me
    /// The room every test uses.
    static let room = try! RoomId("!send:example.org")

    /// The store.
    let schema: SchemaFixture
    /// The writer.
    let writer: FencedWriter
    /// Reader snapshots.
    let readers: ReaderPool
    /// The change feed.
    let feed: ChangeFeed
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// The scripted homeserver.
    let server: ScriptedSendServer
    /// Submits commands as the app does.
    let submitter: InboxCommandSubmitter
    /// Imports them as the owner does.
    let importer: CommandImporter
    /// The inbox.
    let inbox: InboxWriter
    /// This process's echoes.
    let submissions: OutgoingSubmissions
    /// The account's staging folder.
    let staging: URL
    /// The clocks of the pipeline, the importer and the engines the harness starts, moved only by the test.
    let time: ManualTimeSource
    /// EI's history share as the registry holds it, for a test that runs one of its steps directly.
    let history: ShareHistoryKind
    /// The pipeline's dependencies, for a test that evaluates one of its steps' rules directly.
    let context: SendContext
    /// The test-VFS world the harness's files belong to, when the test asked to observe their I/O.
    let storage: HarnessWorld
    /// The clock the connectivity bounds of its importer and its engines are judged on (`TestBoundClock`).
    let bound: TestBoundClock

    /// A harness whose room is joined, its writer maintaining `projections`, its pipeline composed for `profile`, reading
    /// the homeserver's time from `homeserverClock`, the server's upload limit from `uploadLimit` and its advertised
    /// versions from `versions`, its store bound to `me` when `binding` says so, its send context counting in `census`,
    /// and its files (store and inbox) in a test-VFS world of their own when `storage` is `.observed`; its pipeline reads
    /// rooms through `sendFacts` when given (a test that makes the send's decision disagree with the store), else DC's.
    static func make(
        projections: SendProjections = .relations, profile: DataCoreProfile = .member, homeserverClock: any HomeserverClock = FixedHomeserverClock(),
        uploadLimit: any UploadLimitSource = UnknownUploadLimit(), versions: any SupportedVersionsReading = AdvertisedVersions.unknown,
        binding: HarnessBinding = .unbound, census: ResourceCensus = .standalone(), storage: HarnessStorage = .unobserved,
        sendFacts: (any RoomFactsSource)? = nil
    ) async throws -> SendHarness {
        let bindingModules: [any SchemaModule.Type] =
            switch binding {
            case .unbound, .bound: [BindingFixtureModule.self]
            case .gatePending: [GatedBindingFixtureModule.self]
            }
        let modules = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + bindingModules + [E2EEModule.self])
        let root = try TestScratch.newFolder(named: "send")
        let world: HarnessWorld =
            switch storage {
            case .unobserved: .unobserved
            case .observed: .observed(try TestStorage.world(at: root))
            }
        let schema = try SchemaFixture(rootURL: root, modules: modules, creation: .useExisting)
        _ = try await StoreTemplates.createAccountStore(schema.store, modules: modules, creator: .app)
        let time = ManualTimeSource()
        let plaintexts = TestPlaintexts()
        let registry =
            switch projections {
            case .relations: try ProjectionRegistry([RelationsIndex(ownUser: me, plaintext: plaintexts)])
            case .relationsAndSummaries:
                try ProjectionRegistry([
                    RelationsIndex(ownUser: me, plaintext: plaintexts), RoomSummary(ownUser: me, plaintext: plaintexts, previewWords: SummaryFixture.words),
                ])
            case .relationsAndSummariesOfStoredDecryptions:
                try ProjectionRegistry([
                    RelationsIndex(ownUser: me, plaintext: DecryptedRelationPlaintext()),
                    RoomSummary(ownUser: me, plaintext: DecryptedRelationPlaintext(), previewWords: SummaryFixture.words),
                ])
            }
        let lease = try await FileLeaseAcquirer(modules: schema.modules, build: BuildIdentity.buildNumber).acquire(schema.store, as: .app, wait: .immediate)
        let feed = ChangeFeed()
        let writer = try FencedWriter(store: schema.store, lease: lease, registry: registry, sealing: schema.keys, feed: feed)
        let readers = try schema.readers()
        let server = ScriptedSendServer()
        let own = OwnDevice(user: me, device: try DeviceId("SENDDEVICE"), account: schema.store.account)
        let facts = DataCoreRoomFacts(account: me)
        let staging = schema.store.paths.staging
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        var kinds = IntentKindRegistry()
        let editor = SharedDocumentEditor(account: me, accountKey: schema.store.account, sender: server)
        try kinds.register(SharedDocumentEditKind<UserDocuments>(editor: editor))
        try kinds.register(SharedDocumentEditKind<IdentityDocuments>(editor: editor))
        let encryptionContext = EncryptionContext(
            device: own, facts: facts, policy: FixedSharingPolicy(.crossSignedOrIdentityless), homeserverClock: FixedHomeserverClock(), time: time.timeSource)
        let encryption = EncryptionService(context: encryptionContext, creator: IntentCreator(kinds: kinds))
        let verification = VerificationService(
            device: own, creator: IntentCreator(kinds: kinds), clock: FixedHomeserverClock(), room: UnavailableRoomTransport(),
            release: BlockedSendRelease(context: encryptionContext, kinds: kinds))
        let decryption = DecryptionService(device: own, creator: IntentCreator(kinds: kinds), sources: .detached)
        var sharing = kinds
        try sharing.register(
            ShareHistoryKind(
                device: own, sender: server, facts: facts, staging: schema.store.paths.stagingFolder, readers: readers, decryption: decryption,
                creator: IntentCreator(kinds: kinds)))
        let history = ShareHistoryKind(
            device: own, sender: server, facts: facts, staging: schema.store.paths.stagingFolder, readers: readers, decryption: decryption,
            creator: IntentCreator(kinds: sharing))
        try kinds.register(history)
        let context = SendContext(
            device: own, sender: server, transfers: server, facts: sendFacts ?? facts, encryption: encryption, verification: verification,
            custody: OpenSendCustody(),
            readers: readers, feed: feed,
            staging: staging, temporary: TemporaryPlaintextRoot(url: try TestScratch.newFolder(named: "plain")), uploadLimit: uploadLimit,
            versions: versions, homeserverClock: homeserverClock, time: time.timeSource, census: census)
        let pipeline = SendPipeline(context: context, profile: profile)
        try pipeline.register(into: &kinds)
        let settlement = FetchedEventSettlement(account: me, payloads: NoStoredPayloads())
        let exchange = PageExchange(
            sender: server, account: schema.store.account, writer: writer, settlement: settlement, anomalies: RoomAnomalies(kinds: kinds), time: time.timeSource)
        let pagination = PaginationController(
            exchange: exchange, readers: readers,
            focus: ContextLoader(sender: server, account: schema.store.account, readers: readers, writer: writer, settlement: settlement, time: time.timeSource),
            threads: ThreadLoader(sender: server, account: schema.store.account, readers: readers, writer: writer, settlement: settlement, time: time.timeSource))
        try HistoryFills(controller: pagination, readers: readers).register(into: &kinds)
        var handlers = CommandHandlerRegistry()
        try pipeline.register(into: &handlers, kinds: kinds)
        try HistoryFills.register(into: &handlers, kinds: kinds)
        let inbox = try await InboxWriter.open(schema.store.paths, profile: ConnectionProfile(.app), sealing: schema.keys, modules: .inbox)
        let submitter = InboxCommandSubmitter(inbox: inbox, account: schema.store.account, role: .app, signals: NoSignals(), localImports: ImportTrigger())
        let bound = TestBoundClock(time: time.timeSource)
        let harness = SendHarness(
            schema: schema, writer: writer, readers: readers, feed: feed, kinds: kinds, server: server, submitter: submitter,
            importer: CommandImporter(inbox: inbox, writer: writer, handlers: handlers, time: time.timeSource, wallClock: bound.clock), inbox: inbox,
            submissions: OutgoingSubmissions(), staging: staging, time: time, history: history, context: context, storage: world, bound: bound)
        switch binding {
        case .unbound:
            break
        case .bound:
            try await harness.write { txn throws(StoreFailure) in
                try txn.execute(BindingFixtureStatement.insert, try txn.intern(me), effect: .bookkeeping)
            }
        case .gatePending:
            try await harness.write { txn throws(StoreFailure) in
                try txn.execute(GatedBindingFixtureStatement.insert, try txn.intern(me), effect: .bookkeeping)
            }
        }
        try await harness.join(room)
        return harness
    }

    /// Joins `room` with a complete snapshot of a two-member unencrypted room.
    func join(_ room: RoomId) async throws {
        try await join(room, state: try UnreadFixture.baseState(of: room))
    }

    /// Joins `room` with `state` as a complete snapshot.
    func join(_ room: RoomId, state: [Decoded<TimelineEvent>]) async throws {
        let delta = try RoomEvents.join(RoomEvents.fullSnapshot(state), in: room)
        try await write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                _ = try RoomStateIngest(account: Self.me).apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// Records an invite to `room` with stripped events given as JSON texts, as a sync `rooms.invite` section does.
    func invite(_ room: RoomId, stripped: [String]) async throws {
        let events = try stripped.map { text in
            Decoded<StrippedStateEvent>.decode(from: try JSONDocument.parse(Array(text.utf8)).root)
        }
        let delta = try RoomEvents.delta(.invite(StrippedRoomState(events: events)), RoomEvents.after([]), in: room)
        try await write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                _ = try RoomStateIngest(account: Self.me).apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// Creates this device's Olm account, as device bootstrap does: EI's flows read it to apply any input.
    func createOlmAccount() async throws {
        let own = OwnDevice(user: Self.me, device: try DeviceId("SENDDEVICE"), account: schema.store.account)
        try await write { txn throws(StoreFailure) in
            do {
                try OlmAccountStore.create(try DeviceIdentity.generate(for: own), in: &txn)
            } catch {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "test account generation failed"))
            }
        }
    }

    /// Lists `room` as the direct chat with `user` in a valid `m.direct` entry.
    func setDirect(_ room: RoomId, user: UserId) async throws {
        try await write { txn throws(StoreFailure) in
            try txn.execute(SummaryTestDirect.insert, Parameters(user.rawValue, room.rawValue), effect: .bookkeeping)
            try txn.execute(SummaryTestTouch.meta, NoBindings(), effect: .changes([.accountData: [.room(room)]]))
        }
    }

    /// Submits a send as the UI does and imports it; returns its intent, which `settle(_:)` waits for.
    @discardableResult
    func submit(_ send: SendRoomEventCommand, origin: CommandOrigin = .ui) async throws -> IntentID {
        let receipt = try await SendSubmitter(submitter: submitter, submissions: submissions).submit(send, origin: origin)
        _ = try await importer.importPending()
        return IntentID(receipt.id)
    }

    /// Submits a command of another kind on the room's lane and imports it; returns its intent.
    @discardableResult
    func submit<Payload: CommandPayload>(_ payload: Payload, lane: Lane = .serial(.room(room))) async throws -> IntentID {
        let command = try Command(payload, lane: lane, origin: .ui)
        _ = try await submitter.submit(command)
        _ = try await importer.importPending()
        return IntentID(command.id)
    }

    /// Starts an intent engine on `time` (its loop a tracked task of `time`'s activity), after registering a wait for each
    /// of `intents`, and returns once it has nothing left to do (`runUntilQuiescent()`): the test then reads, adds a
    /// stimulus (a commit, a released `PUT`, a clock advance) followed by `SendRun.settle()`, and stops the engine with
    /// `SendRun.stop()`. The loop is started by `runUntilQuiescent()` alone, so `stop()` ends the only loop there is.
    func launch(watching intents: [IntentID] = []) async throws -> SendRun {
        let engine = IntentEngine(writer: writer, readers: readers, feed: feed, kinds: kinds, conditions: AlwaysOnline(), time: time.timeSource, jitter: .none, wallClock: bound.clock)
        var watches: [IntentWatch] = []
        for intent in intents {
            watches.append(await engine.watch(intent))
        }
        _ = try await engine.runUntilQuiescent()
        return SendRun(engine: engine, watches: watches, server: server)
    }

    /// Runs an intent engine on `time` until it has nothing left to do (`runUntilQuiescent()`), stops it, and returns how
    /// each of `intents` ended, in order: `nil` for one that had not settled by then (it waits on the clock, the server
    /// or another intent).
    func settle(_ intents: [IntentID]) async throws -> [IntentOutcome?] {
        let run = try await launch(watching: intents)
        let outcomes = run.outcomes
        await run.stop()
        return outcomes
    }

    /// Runs an intent engine on `time` until it has nothing left to do, stops it, and returns how `intent` ended: `nil`
    /// when it had not settled by then.
    func settle(_ intent: IntentID) async throws -> IntentOutcome? {
        try await settle([intent]).first ?? nil
    }

    /// Runs an intent engine on `time` until it has nothing left to do and stops it, for a test that reads the final
    /// state of intents it holds no ID of (those EI's transport or a recording queued).
    func settle() async throws {
        _ = try await settle([])
    }

    /// Runs `body` while an intent engine runs on `time`, then releases the server's held requests and stops the engine.
    func withEngine<Value: Sendable>(_ body: () async throws -> Value) async throws -> Value {
        let run = try await launch()
        let result: Result<Value, any Error>
        do {
            result = .success(try await body())
        } catch {
            result = .failure(error)
        }
        await run.stop()
        return try result.get()
    }

    /// Runs the intent engine on the clocks of `time` under `conditions` (online unless a test says otherwise) until `condition` holds
    /// on a snapshot, then stops it.
    func runEngine(
        on time: TimeSource, conditions: any WorkConditions = AlwaysOnline(),
        until condition: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Bool
    ) async throws {
        _ = try await runEngine(on: time, conditions: conditions) { snapshot throws(StoreFailure) -> Bool? in try condition(snapshot) ? true : nil }
    }

    /// Runs the intent engine on the clocks of `time` under `conditions` until `read` finds a value on a snapshot, then releases the
    /// server's held requests, stops the engine and returns the value.
    ///
    /// The read runs as the engine starts and again after every commit of the writer's feed, so the run stops at the
    /// commit that made it find something, and what it found was read in that commit's snapshot; no timer and no
    /// wall-clock deadline is involved. A test words its read so it finds a value whichever way the behaviour under test
    /// goes (the item sent, or failed), so a wrong outcome fails the test's assertions instead of leaving the run waiting.
    func runEngine<Value: Sendable>(
        on time: TimeSource, conditions: any WorkConditions = AlwaysOnline(),
        until read: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value?
    ) async throws -> Value {
        let subscription = feed.subscribeToEveryCommit()
        let engine = IntentEngine(writer: writer, readers: readers, feed: feed, kinds: kinds, conditions: conditions, time: time, jitter: .none, wallClock: bound.clock)
        let task = Task { try await engine.run() }
        var wakeups = subscription.wakeups.makeAsyncIterator()
        var found = try await self.read(read)
        while found == nil {
            guard await wakeups.next() != nil else {
                server.release()
                task.cancel()
                throw SendHarnessError.timedOut("the feed ended before the read found its value")
            }
            _ = subscription.drain()
            found = try await self.read(read)
        }
        server.release()
        task.cancel()
        _ = await task.result
        guard let found else {
            throw SendHarnessError.timedOut("no value")
        }
        return found
    }

    /// Runs the intent engine on the clocks of `time` until it stops by itself (a remote step reported the ownership
    /// lost, as an injected crash point does), and returns how its run ended; no condition, timer or deadline is
    /// involved, so a test calls it only where the engine is certain to stop.
    func runEngineUntilItStops(on time: TimeSource) async -> Result<Void, any Error> {
        let engine = IntentEngine(writer: writer, readers: readers, feed: feed, kinds: kinds, conditions: AlwaysOnline(), time: time, jitter: .none, wallClock: bound.clock)
        let ended = await Task { try await engine.run() }.result
        server.release()
        return ended.map { _ in () }
    }

    /// Merges `events` at the live end and reconciles outgoing rows in the same transaction, as the batch pipeline's
    /// settlement does.
    func sync(_ events: [UnreadEvent], edges: SyncTimelineEdges) async throws {
        let room = Self.room
        let batch = try ServerOrderedBatch(room: room, events: events.map(\.batchEvent), arrival: .liveSync, edges: .sync(edges))
        let envelopes = try events.map { event throws -> TimelineEvent in
            guard case .valid(let decoded, _) = TimelineEvent.decode(try JSONDocument.parse(event.batchEvent.raw).root, room: .container(room)) else {
                throw SendHarnessError.malformed(event.id.rawValue)
            }
            return decoded
        }
        try await write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                let evidence = ContinuityEvidence.ofSync(edges, eventCount: batch.events.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
                _ = try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn)
                try OutgoingReconciliation.settle(envelopes, room: room, account: Self.me, in: &txn)
            }
        }
    }

    /// The row of `transaction`.
    func outgoing(_ transaction: TransactionId) async throws -> OutgoingLookup {
        try await read { snapshot throws(StoreFailure) in try OutgoingRows.record(of: transaction, in: snapshot) }
    }

    /// The content of `transaction`'s row.
    func content(_ transaction: TransactionId) async throws -> JSONObject? {
        try await read { snapshot throws(StoreFailure) -> JSONObject? in
            guard case .found(let record) = try OutgoingRows.record(of: transaction, in: snapshot) else {
                return nil
            }
            return try OutgoingRows.content(of: record, in: snapshot)
        }
    }

    /// The header of an intent.
    func intent(_ intent: IntentID) async throws -> IntentLookup<IntentHeader> {
        try await read { snapshot throws(StoreFailure) in try IntentRecords.header(of: intent, in: snapshot) }
    }

    /// The kinds and states of every intent, oldest first.
    func intents() async throws -> [String] {
        try await read { snapshot throws(StoreFailure) in try snapshot.query(SendIntentsProbe.all, NoBindings()) }
    }

    /// The world of the harness's files: a test that made the harness with `storage: .observed` reads its sync ledger.
    func observedWorld() throws -> SQLiteTestWorld {
        guard case .observed(let world) = storage else {
            throw SendHarnessError.unobserved
        }
        return world
    }

    /// The repository over this harness.
    var repository: OutgoingRepository {
        OutgoingRepository(readers: readers, submissions: submissions, inbox: .inbox(inbox))
    }

    /// Runs `body` in one commit.
    @discardableResult
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await SchemaFixture.write(writer, body)
    }

    /// Runs `body` on a snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }

    /// A text message into the room.
    static func text(_ body: String) throws -> SendRoomEventCommand {
        SendRoomEventCommand(room: room, transaction: .generate(), eventType: try EventType("m.room.message"), content: content(body))
    }

    /// A text content.
    static func content(_ body: String) -> JSONObject {
        JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: .string(body))])
    }
}

/// The projections a harness's writer maintains.
enum SendProjections {
    /// The relations index only.
    case relations
    /// The relations index and the room summaries (direct chats are found through them).
    case relationsAndSummaries
    /// Both, reading encrypted events' content from EI's stored decryptions as the engine composes them
    /// (`DecryptedRelationPlaintext`), for a test that decrypts real Megolm messages.
    case relationsAndSummariesOfStoredDecryptions
}

/// An intent engine a harness started on its manual clocks (`runUntilQuiescent()`), with the waits registered for the
/// intents the test watches.
struct SendRun {
    /// The engine.
    let engine: IntentEngine
    /// The watched intents' waits, in the order the test named them.
    let watches: [IntentWatch]
    /// The server whose held requests `stop()` releases.
    let server: ScriptedSendServer

    /// Returns once the engine and everything it set in motion wait for a stimulus: a commit, a clock advance or an
    /// answer of the server.
    func settle() async throws {
        _ = try await engine.runUntilQuiescent()
    }

    /// How each watched intent ended so far, in order: `nil` for one that has not settled.
    var outcomes: [IntentOutcome?] {
        watches.map(\.settled)
    }

    /// Releases the server's held requests and stops the engine; returns once its loop has ended.
    func stop() async {
        server.release()
        await engine.stop()
    }
}

/// Why the harness gave up.
enum SendHarnessError: Error {
    /// The engine's run ended before a read found its value.
    case timedOut(String)
    /// A test event did not decode.
    case malformed(String)
    /// A test asked for the world of a harness made without one (`storage: .unobserved`).
    case unobserved
}

/// Whether a harness's files join a test-VFS world of their own (docs/TESTING.md "Stores").
enum HarnessStorage: Sendable {
    /// They share the process's default VFS bookkeeping; nothing reads their I/O.
    case unobserved
    /// They join a world over the harness's folder, whose sync ledger the test reads.
    case observed
}

/// The world a harness's files joined, if any.
enum HarnessWorld: Sendable {
    /// None: the harness was made with `storage: .unobserved`.
    case unobserved
    /// This world, over the harness's folder.
    case observed(SQLiteTestWorld)
}

/// Every intent's kind and state code as `kind:state`, oldest first.
enum SendIntentsProbe: StoreQuery {
    /// All rows.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// `kind:state`.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT kind || ':' || state FROM intent ORDER BY created_commit, rowid" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
